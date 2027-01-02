import WebKit

public struct CaptureFailure: LocalizedError, Sendable {
    public let errorDescription: String?

    init(_ reason: String) { errorDescription = reason }
}

/// Reads one page in a web view without cookies, pictures or resources of other sites. Mac and phone share it.
@MainActor public final class WebCapture:NSObject, WKNavigationDelegate {
    public struct Page: Sendable {
        public let title:String
        public let markdown:String
        public let url:URL
        /// What the page says about itself, in its own words. Empty when it says nothing.
        public let author, published:String

        public init(title:String, markdown:String, url:URL, author:String = "", published:String = "") {
            (self.title,self.markdown,self.url,self.author,self.published) = (title,markdown,url,author,published)
        }
    }
    private var failure:Error?
    private var finished = false
    private var origin:URL?
    private var fixtureMode = false
    private var passedMedium = false

    public override init() { super.init() }

    private static let resourceRules = #"""
    [
      {"trigger":{"url-filter":".*","resource-type":["image"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https?://","load-type":["third-party"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://","load-type":["third-party"]},"action":{"type":"block"}}
    ]
    """#
    private static let resourcePolicy = Task { @MainActor in
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SparkWebCapture-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        guard let store = WKContentRuleListStore(url:folder) else {
            throw CaptureFailure("无法启用网页资源拦截，可手动粘贴正文。")
        }
        let rules:WKContentRuleList = try await withCheckedThrowingContinuation { completion in
            store.compileContentRuleList(forIdentifier:"CaptureResources",encodedContentRuleList:resourceRules) { rules,error in
                if let rules {completion.resume(returning:rules)}
                else {completion.resume(throwing:error ?? CaptureFailure("无法启用网页资源拦截，可手动粘贴正文。"))}
            }
        }
        return rules
    }

    public static func configuration() async throws -> WKWebViewConfiguration {
        let rules = try await resourcePolicy.value
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(rules)
        return config
    }

    static func valid(_ url:URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil && url.user == nil && url.password == nil
    }

    public static func allows(_ url:URL,from origin:URL) -> Bool {
        guard Self.valid(url), let source=origin.host?.lowercased(), let host=url.host?.lowercased(),
              (url.port ?? 443) == (origin.port ?? 443) else {return false}
        return host == source || host == "www."+source || "www."+host == source
    }
    public func webView(_ webView:WKWebView, decidePolicyFor response:WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else {return .cancel}
        if fixtureMode {return response.response.url?.absoluteString == "about:blank" ? .allow : .cancel}
        if let response = response.response as? HTTPURLResponse, let origin, let url = response.url,
           Self.allows(url, from: origin) {
            do { try CapturePolicy.check(response.statusCode) }
            catch { failure = error; return .cancel }
        }
        guard let http=response.response as? HTTPURLResponse, let origin, let url=http.url,
              Self.allows(url,from:origin), (200..<300).contains(http.statusCode),
              ["text/html","application/xhtml+xml"].contains(http.mimeType?.lowercased() ?? "") else {
            failure=CaptureFailure("网页未成功加载，可能需要登录，或已跳转到其他网站。请检查地址或手动粘贴。")
            return .cancel
        }
        return .allow
    }
    private var navigation = CapturePolicy()
    public func webView(_ webView:WKWebView, decidePolicyFor action:WKNavigationAction) async -> WKNavigationActionPolicy {
        if fixtureMode {
            return action.targetFrame?.isMainFrame == true && action.request.url?.absoluteString == "about:blank"
                ? .allow : .cancel
        }
        guard action.targetFrame?.isMainFrame == true, let url = action.request.url, Self.valid(url),
              action.request.httpMethod == "GET",
              let origin else {
            if action.targetFrame?.isMainFrame == true {
                failure = CaptureFailure("网页跳转到了其他网站，可能需要登录或验证。请打开原网页，或手动粘贴。")
            }
            return .cancel
        }
        if !passedMedium, CapturePolicy.isMediumIdentity(url, from: origin) {
            (passedMedium, finished) = (true, false)
            return .allow
        }
        guard navigation.visit(url, from: origin) else {
            if action.targetFrame?.isMainFrame == true {
                failure = CaptureFailure("网页跳转到了其他网站，可能需要登录或验证。请打开原网页，或手动粘贴。")
            }
            return .cancel
        }
        finished = false
        return .allow
    }
    /// Only the first answer counts.
    @MainActor private final class Answer {
        private var waiting:CheckedContinuation<[String],any Error>?
        init(_ waiting:CheckedContinuation<[String],any Error>) { self.waiting = waiting }
        func give(_ result:Result<[String],any Error>) { waiting?.resume(with:result); waiting = nil }
    }
    public func webView(_ view:WKWebView,didFinish navigation:WKNavigation!) { finished = true }
    public func webView(_ view:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { if failure == nil {failure = error} }
    public func webView(_ view:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { if failure == nil {failure = error} }
    public func capture(_ url:URL, requiresBody:Bool = false, fixture:String? = nil) async throws -> Page {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { throw URLError(.badURL) }
        if parts.scheme?.lowercased() == "http" {
            parts.scheme = "https"
            if parts.port == 80 { parts.port = nil }
        }
        guard let secure = parts.url, Self.valid(secure) else { throw URLError(.badURL) }
        if let fixture { return try await load(secure, requiresBody: requiresBody, fixture: fixture) }
        return try await CapturePolicy.retry { try await self.load(secure, requiresBody: requiresBody, fixture: nil) }
    }

    private func load(_ url: URL, requiresBody: Bool, fixture: String?) async throws -> Page {
        guard fixture != nil || ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] != "1" else {
            throw CaptureFailure("当前运行环境暂停了网页读取，可手动粘贴正文。")
        }
        let config = try await Self.configuration()
        try Task.checkCancellation()
        let view = WKWebView(frame:CGRect(x:0,y:0,width:1280,height:900),configuration:config)
        origin = url
        fixtureMode = fixture != nil
        navigation = CapturePolicy(); failure=nil; finished=false; passedMedium=false
        view.customUserAgent = "Spark/1.0"
        view.navigationDelegate = self
        defer { view.stopLoading(); view.navigationDelegate = nil }
        if let fixture {
            let offline = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; form-action 'none'">"#
            view.loadHTMLString(offline+fixture,baseURL:nil)
        } else { view.load(URLRequest(url:url,timeoutInterval:22)) }
        var last:[String] = [], stable = 0
        // A page whose scripts are always busy would otherwise hold up all the others for half an hour.
        var end = ContinuousClock.now + .seconds(75)
        for i in 0..<100 where ContinuousClock.now < end {
            let before = ContinuousClock.now
            try await Task.sleep(for:.milliseconds(300))
            // The phone put the app to sleep, and the page with it.
            let slept = ContinuousClock.now-before
            if slept > .seconds(3) {end += slept}
            if let failure { throw failure }
            guard finished || i > 30 else { continue }
            guard let finalURL = fixtureMode ? url : view.url, Self.allows(finalURL,from:url) else {continue}
            let values = try await Self.values(view, finalURL, requiresBody)
            try Task.checkCancellation()
            if let failure {throw failure}
            guard values.count >= 4, fixtureMode || view.url == finalURL else {continue}
            let snapshot = values + [finalURL.absoluteString]
            stable = last == snapshot ? stable+1 : 0
            last = snapshot
            guard stable >= 4 && i >= 10 else {continue}
            if values[3] == "challenge" { throw CapturePolicy.Blocked(status: nil) }
            if !values[3].isEmpty {throw CaptureFailure(values[3])}
            if !values[1].isEmpty && (!requiresBody || values[2] == "body") {
                // Medium shows a reader who is not signed in only the beginning of a story for members.
                if requiresBody, passedMedium || CapturePolicy.isMedium(finalURL),
                   try await view.evaluateJavaScript(Self.memberOnly, in: nil, contentWorld: .defaultClient) as? Bool == true {
                    throw CaptureFailure(CapturePolicy.paidBeginning)
                }
                return Page(title:values[0],markdown:values[1],url:finalURL,author:values.count > 4 ? values[4] : "",published:values.count > 5 ? values[5] : "")
            }
        }
        throw CaptureFailure("未提取到可读正文。请检查原网页，或手动粘贴。")
    }

    /// What the page tells search engines, or the label that Medium puts above such a story.
    private static let memberOnly = #"""
    [...document.querySelectorAll('script[type="application/ld+json"]')].some(s => /"isAccessibleForFree"\s*:\s*"?false/i.test(s.textContent))
      || [...document.querySelectorAll('article p, article span, article button, article div')].some(e => e.textContent.trim() === 'Member-only story')
    """#

    private static func values(_ view: WKWebView, _ finalURL: URL, _ requiresBody: Bool, privateSession: Bool = false) async throws -> [String] {
            let values: [String] = try await withCheckedThrowingContinuation { completion in
                let answer = Answer(completion)
                // A page that keeps its scripts busy never answers.
                Task { try? await Task.sleep(for:.seconds(20)); answer.give(.failure(URLError(.timedOut))) }
                view.callAsyncJavaScript("const articleOf = "+Self.article+"\nreturn ("+Self.extract+")(pageURL,wantsArticle,privateSession)",
                    arguments:["pageURL":finalURL.absoluteString,"wantsArticle":requiresBody,"privateSession":privateSession],in:nil,in:.defaultClient) { result in
                    answer.give(result.map { $0 as? [String] ?? [] })
                }
            }
            return values
    }

    /// The caller owns a temporary, site-isolated window. Never export its cookie store.
    public static func readVisibleArticle(_ view: WKWebView, original: URL) async throws -> Page {
        guard let address = view.url, !view.isLoading, valid(original),
              address.absoluteString == original.absoluteString else {
            throw CaptureFailure("请先回到原文链接，等待加载完成。")
        }
        let fields = try await values(view, address, true, privateSession: true)
        try Task.checkCancellation()
        guard address == view.url, !view.isLoading, fields.count >= 4, fields[3].isEmpty,
              fields[2] == "body", !fields[1].isEmpty else {
            throw CaptureFailure("没有读到完整正文，原稿已保留。")
        }
        return Page(title: fields[0], markdown: fields[1], url: original,
                    author: fields.count > 4 ? fields[4] : "", published: fields.count > 5 ? fields[5] : "")
    }

    /// Removes advertising, sharing, comments and recommendations from a copy of the page and returns the
    /// element that holds the article, or null when the page gives no clear sign of it. The rules follow
    /// packages/foundation/article_text.py.
    private static let article = #"""
            root => {
              const words = s => new Set(s.split(' '))
              const clutter = words('ad ads adv advert adverts advertisement advertisements advertising advertorial adsbygoogle adsense adslot adbox adwrap adwrapper adcontainer adunit dfp guanggao sponsor sponsored sponsors promo promos promoted promotion taboola outbrain share shares sharing sharebar sharedaddy addthis addtoany social sns newsletter newsletters subscribe signup cookie cookies gdpr consent popup modal breadcrumb breadcrumbs sidebar menu navbar nav navigation pagination pager toolbar copyright footer qrcode reward donate dashang skiplink tags taglist crumbs cta offer offers overlay dropdown')
              const related = words('related recommend recommended recommendation recommendations recirc recirculation readmore readnext morefrom trending popular tuijian xiangguan nocontent')
              const comments = words('comments commentlist commentform comment disqus respond replies pinglun')
              const describes = /^(?:has|no|not|with|without|is|tag|category|format|status|type|topic|section)[-_]/i
              const content = /(?:^|\s)(?:(?:entry|post|article|story|blog|news|rich[-_]media|single|markdown)[-_]?(?:content|body|text)|js_content|artibody|articlebody|articlecontent|markdown-body|post|article|story|entry)(?:\s|$)/i
              const label = /^[^\p{L}\p{N}]*(?:(?:third[- ]party\s+)?(?:advertise?ment|advertising|sponsored(?:\s+(?:content|links?))?)(?:[^\p{L}\p{N}]+(?:continue\s+reading|scroll|story\s+continues|article\s+continues)[\p{L}\s]{0,40})?|(?:story|article)\s+continues\s+(?:below|after)(?:\s+(?:this\s+)?(?:advertisement|ad))?|subscribe(?:\s+now)?|share(?:\s+this(?:\s+(?:article|post|story))?)?|prefer\s+[^.!?。！？]{1,40}\s+on\s+google|here['’]s\s+a\s+preview\s+of\s+(?:a|another)\s+related\s+post[^.!?。！？]{0,60}|sign\s+up|learn\s+more|read\s+full\s+story|skip\s+(?:advertisement|ad)|skip\s+past\s+[\p{L}\s]{0,40}|discussion\s+about\s+this\s+post|ready\s+for\s+more|广告|廣告|赞助(?:内容|商)|推广|文章继续|广告后继续)[^\p{L}\p{N}]*$/iu
              const more = /^[^\p{L}\p{N}]*(?:related(?:\s+(?:articles?|stories|posts?|content|topics?|coverage|reading|news|links?|sponsors?))?|recommended(?:\s+(?:for\s+you|reading|articles?|stories|posts?))?|you\s+(?:may|might)\s+(?:also\s+)?(?:like|enjoy)|more\s+(?:from|stories|articles|news|like\s+this)[^.!?]{0,40}|read\s+(?:next|also)|also\s+read|most\s+(?:read|popular|viewed)|popular\s+(?:posts?|stories|articles)|trending(?:\s+now)?|latest\s+(?:news|posts?|stories)|相关(?:阅读|文章|新闻|推荐|内容|资讯|报道)|推荐(?:阅读|文章|内容)|猜你喜欢|热门(?:文章|推荐|阅读|新闻)|最新(?:文章|资讯|新闻)|更多(?:文章|精彩|新闻|推荐|内容)|大家都在看|延伸阅读)[^\p{L}\p{N}]*$/iu
              const author = /^[^\p{L}\p{N}]*(?:about\s+the\s+authors?|关于作者|作者(?:简介|介绍))[^\p{L}\p{N}]*$/iu
              const teaser = /^[^\p{L}\p{N}]*(?:continue\s+reading|read\s+(?:more|full\s+story)|阅读全文|继续阅读|查看全文)[^\p{L}\p{N}]*$/iu
              const invitation = /^[^\p{L}\p{N}]*(?:read(?:\s+(?:more|full\s+story))?|learn\s+more|阅读更多|了解更多|查看更多)[^\p{L}\p{N}]*$/iu
              const invite = /^[^\p{L}\p{N}]*subscribe\s+to\s+[^.!?。！？]{1,40}$/iu
              const wide = /[\u0e00-\u0eff\u1000-\u109f\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/g
              const sentence = /[。！？；.!?…]["'”’」』)）\]]*$/
              const block = /^(?:P|DIV|SECTION|ARTICLE|MAIN|HEADER|ASIDE|BLOCKQUOTE|PRE|FIGURE|FIGCAPTION|UL|OL|DL|TABLE|HR|H[1-6]|FORM|FIELDSET|DETAILS|SUMMARY)$/
              const line = /^(?:LI|TR|DT|DD|TD|TH)$/
              const clean = s => s.replace(/\s+/g,' ').trim()
              const weight = s => s.length + (s.match(wide) || []).length
              const none = {text:0,links:0,prose:0}
              let sizes = new Map()
              const of = e => sizes.get(e) || none
              // For each element: its text, the part of it in links, and the part in running text.
              const measure = () => {
                sizes = new Map()
                let run = '', link = 0, links = 0, owner = root
                const flush = () => {
                  const text = clean(run), size = weight(text), own = sizes.get(owner)
                  own.text += size
                  own.links += Math.min(link,size)
                  if (link*2 <= size && (size-link >= 50 || size-link >= 20 && sentence.test(text))) own.prose += size
                  run = ''; link = 0
                }
                const visit = e => {
                  const own = {text:0,links:0,prose:0}, edge = e === root || block.test(e.tagName) || line.test(e.tagName)
                  const outer = owner
                  sizes.set(e,own)
                  if (edge) { if (e !== root) flush(); owner = e }
                  if (e.tagName === 'A') links++
                  for (const kid of e.childNodes) {
                    if (kid.nodeType === 3) { run += kid.data; if (links) link += weight(clean(kid.data)) }
                    else if (kid.nodeType === 1) {
                      visit(kid)
                      for (const key in own) own[key] += sizes.get(kid)[key]
                    }
                  }
                  if (e.tagName === 'A') links--
                  if (edge) { flush(); owner = outer }
                }
                visit(root)
              }
              // Letters between digits are part of a random code.
              const names = value => value.replace(/[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}/gi,' ').split(/\s+/).filter(name => name && !describes.test(name))
                .flatMap(name => name.replace(/([a-z])([A-Z])/g,'$1-$2').toLowerCase().split(/[^\p{L}\p{N}]+/u))
                .map(part => part.replace(/^(\p{L}+)\p{N}+$/u,'$1'))
              const has = (list,set) => list.some(name => set.has(name))
              const attribute = (e,name) => e.getAttribute(name) || ''
              const isContent = e => e.tagName === 'ARTICLE' || /articlebody/i.test(attribute(e,'itemprop'))
                || /^(?:DIV|SECTION|TD)$/.test(e.tagName) && content.test(attribute(e,'class')+' '+attribute(e,'id'))
              root.querySelectorAll('video,audio,iframe,object,canvas').forEach(e => e.remove())
              measure()
              const total = of(root).prose
              const isClutter = e => {
                const {prose,text,links} = of(e), small = prose <= 400 && prose*2 <= total
                if (e.tagName === 'INS') return /adsbygoogle/.test(attribute(e,'class'))
                if (/^(?:MAIN|PRE|H[1-6])$/.test(e.tagName) || !block.test(e.tagName) && !/^(?:LI|TR)$/.test(e.tagName) && !e.tagName.includes('-')) return false
                if (attribute(e,'data-component-name') === 'DigestPostEmbed' || attribute(e,'data-spacefinder-role') === 'richLink') return small
                // A preview of another article ends with a link to the rest of it.
                if (e.tagName === 'BLOCKQUOTE') return prose*2 <= total && teaser.test(clean([...e.querySelectorAll('a')].slice(-1)[0]?.textContent || ''))
                if (/^(?:complementary|banner|contentinfo|search)$/.test(attribute(e,'role'))) return small
                if (/display\s*:\s*none/.test(attribute(e,'style'))) return small
                const own = names(attribute(e,'class')), all = [...own,...names(attribute(e,'id'))]
                // Comments are often longer than the article.
                if (has(all,comments)) return total-prose >= 200 || !prose
                // The id of a section is often made from its heading, which can be about any of these words.
                const part = e.tagName === 'SECTION' && prose && links*2 <= text ? own : all
                if (has(part,clutter)) return small
                return has(part,related) && (small || has(own,related) && prose*3 <= total)
              }
              const keep = new Set()
              for (const e of root.querySelectorAll('*')) {
                if (!isContent(e) || of(e).prose*4 < total) continue
                for (let node = e; node && !keep.has(node); node = node.parentElement) keep.add(node)
              }
              const prune = e => {
                for (const kid of [...e.children]) {
                  if (!keep.has(kid) && isClutter(kid)) kid.remove()
                  else if (kid.tagName !== 'PRE') prune(kid)
                }
              }
              prune(root)
              measure()
              const all = of(root).prose
              if (all < 200) return null
              const marked = [...root.querySelectorAll('*')].filter(isContent)
              let best = marked.reduce((a,b) => !a || of(b).prose > of(a).prose ? b : a, null)
              if (best) {
                // Some pages split one article over several equal elements, and lists of articles look the same.
                const key = e => [e.tagName,attribute(e,'class'),attribute(e,'itemprop')].join('\n')
                const equal = marked.filter(e => key(e) === key(best) && of(e).prose*10 >= of(best).prose)
                while (!equal.every(e => best.contains(e))) best = best.parentElement
                if (of(best).prose*10 < all*6) best = null
              }
              let main = best || root
              for (; !best;) {
                // Go down only while nothing but short scraps stays behind.
                const inner = [...main.children].find(e => of(e).prose*100 >= of(main).prose*99 && /^(?:DIV|SECTION|MAIN|ARTICLE|FORM|TABLE|TBODY|TR|TD|CENTER)$/.test(e.tagName))
                if (!inner) break
                const text = of(main).text-of(inner).text, links = of(main).links-of(inner).links
                if (text > of(main).text/2 && links < of(main).links/2) break
                main = inner
              }
              const isCards = e => {
                const cards = [...e.querySelectorAll('article')].filter(card => !card.parentElement.closest('article') || card.parentElement.closest('article').contains(e))
                return cards.length > 0 && cards.every(card => of(card).prose <= 200)
                  && cards.reduce((sum,card) => sum + of(card).text, 0)*10 >= of(e).text*9
              }
              // Headings such as 相关阅读 go together with the links under them.
              for (const e of [...main.querySelectorAll('h1,h2,h3,h4,h5,h6,p,div,strong,span')]) {
                if (!main.contains(e) || e.textContent.length > 80 || !more.test(clean(e.textContent)) && !author.test(clean(e.textContent))) continue
                let top = e
                while (top.parentElement !== main && clean(top.parentElement.textContent) === clean(e.textContent)) top = top.parentElement
                let next = top.nextElementSibling
                while (next && (!clean(next.textContent) || label.test(clean(next.textContent)))) next = next.nextElementSibling
                const box = top.parentElement
                if (author.test(clean(e.textContent))) { if (box !== main && of(box).prose <= 600 && of(box).prose*3 <= of(main).prose) box.remove() }
                else if (next && (of(next).links*2 > of(next).text || !of(next).prose && next.querySelector('a') || isCards(next))) { next.remove(); top.remove() }
                else if (!next && /^H[1-6]$/.test(e.tagName)) top.remove()
                else if (box !== main && of(box).links*2 > of(box).text-of(top).text && of(box).prose <= 400) box.remove()
              }
              // Cards go after the headings above, which are recognised by the links under them.
              if (best && marked.includes(best)) for (const e of marked) {
                // Cards of other articles are often articles of their own.
                if (e !== best && e.tagName === 'ARTICLE' && best.contains(e) && of(e).prose <= 400
                  && of(e).prose*5 <= of(best).prose && e.querySelector('a[href]')) e.remove()
              }
              // A card links to another article with several lines, one of which is only an invitation to read it.
              for (const e of [...main.querySelectorAll('a')]) {
                const lines = [...e.querySelectorAll('*')].filter(line => block.test(line.tagName) && clean(line.textContent)
                  && ![...line.children].some(kid => block.test(kid.tagName) && clean(kid.textContent)))
                if (lines.length > 1 && of(e).text <= 400 && lines.some(line => invitation.test(clean(line.textContent)))) e.remove()
              }
              // Labels go after the cards, which are recognised by them.
              for (const e of [...root.querySelectorAll('p,div,span,li,a,h1,h2,h3,h4,h5,h6')]) {
                if (!root.contains(e) || e.closest('pre') || e.querySelector('img') || e.textContent.length >= 120) continue
                const text = clean(e.textContent), links = e.querySelectorAll('a')
                // The same words can be a heading, a step in a list or a part of a sentence.
                const button = /^(?:P|DIV)$/.test(e.tagName) && links.length === 1 && clean(links[0].textContent) === text
                let line = e.parentElement
                while (line !== root && !block.test(line.tagName) && !/^(?:LI|TD|TH|DT|DD)$/.test(line.tagName)) line = line.parentElement
                // Only the text on the same line counts, not the paragraphs beside it.
                const beside = of(line).prose - [...line.children].reduce((sum,kid) => sum + of(kid).prose, 0)
                const sentence = /^(?:A|SPAN)$/.test(e.tagName) && beside > 0
                if (button && invite.test(text) || !sentence && label.test(text)) e.remove()
              }
              // Rows of links before and after the text. A titled list after the text can be its sources.
              measure()
              const order = [...main.querySelectorAll('*')].filter(e => block.test(e.tagName) || e.tagName === 'LI')
              const own = e => of(e).prose - [...e.children].reduce((sum,kid) => sum + of(kid).prose, 0)
              const texts = order.flatMap((e,i) => own(e) > 0 ? [i] : [])
              if (texts.length) order.forEach((e,i) => {
                const {text,links,prose} = of(e), ended = i > texts.slice(-1)[0]
                if (!main.contains(e) || prose || i >= texts[0] && !ended || e.querySelector('img')) return
                if (ended && links*2 > text && e.classList.contains('not-prose')) return e.remove()
                if (!/^(?:UL|DIV|SECTION|TABLE)$/.test(e.tagName) || links*10 < text*7 || e.querySelectorAll('a').length < 3) return
                let title = e.previousSibling
                while (title && !clean(title.textContent)) title = title.previousSibling
                if (!ended || !title || title.nodeType === 1 && !/^(?:P|H[1-6])$/.test(title.tagName)) e.remove()
              })
              // Footnotes that the page keeps outside the article.
              const notes = words('footnote footnotes endnote endnotes')
              const found = [...root.querySelectorAll('*')].filter(e => !main.contains(e) && !e.contains(main)
                && block.test(e.tagName) && clean(e.textContent) && has(names(attribute(e,'class')+' '+attribute(e,'id')),notes))
              for (const e of found.filter(e => !found.some(other => other !== e && other.contains(e)))) main.append(e)
              return main
            }
            """#

    private static let extract = #"""
            (pageURL, wantsArticle, privateSession) => {
              if (!document.body) return []
              const candidates = 'article,main,[role="main"],.post-content,.entry-content,.article-body'
              const live = document.querySelector('article,.post-content,.entry-content,.article-body')
                || document.querySelector('main,[role="main"]') || document.body
              const clean = s => s.replace(/\s+/g,' ').trim()
              const titleText = clean(document.title)
              // Who wrote it and when, as the page tells search engines.
              const facts = () => {
                const meta = names => names.map(n => clean(document.querySelector(`meta[property="${n}" i],meta[name="${n}" i],meta[itemprop="${n}" i]`)?.content || '')).find(Boolean) || ''
                const things = []
                for (const script of [...document.querySelectorAll('script[type="application/ld+json"]')].slice(0,20)) {
                  try { const value = JSON.parse(script.textContent); things.push(...[value].flat(), ...[value].flat().flatMap(v => v?.['@graph'] || [])) } catch {}
                }
                const article = things.find(t => t && [t['@type']].flat().some(k => /(?:Article|Posting|Report)$/.test(k)) && (t.author || t.datePublished)) || {}
                const word = v => typeof v === 'string' ? clean(v) : ''
                const names = [article.author].flat().slice(0,20).map(a => word(a) || word(a?.name)).filter(Boolean)
                return [(names.slice(0,3).join('、') || meta(['author','article:author','dc.creator','parsely-author'])).slice(0,200),
                        (word(article.datePublished) || meta(['article:published_time','datePublished','pubdate','publishdate','parsely-pub-date','dc.date'])).slice(0,40)]
              }
              const visible = e => e.getClientRects().length && getComputedStyle(e).visibility !== 'hidden'
              const shortText = clean(document.body.innerText || '')
              const challenge = /just a moment|enable js|enable javascript and cookies|attention required|captcha|完成验证后即可继续访问|人机验证/i
              if (shortText.length <= 1000 && challenge.test(titleText + ' ' + shortText)
                  && ![...live.querySelectorAll('p')].some(p => clean(p.innerText || '').length > 100))
                return ['', '', '', 'challenge']
              const gate = /(?:sign in|log in|login|subscribe|register)\s+(?:now\s+)?to\s+(?:continue|read|view|access)|(?:please\s+)?(?:sign in|log in)\s+to\s+your account|(?:请)?(?:登录|登陆|注册|订阅|付费)\s*后\s*(?:继续\s*)?(?:阅读|查看)|仅限(?:付费)?会员|请完成.{0,8}验证|完成验证后即可继续访问/i
              const blockedTitle = /^(?:403(?: forbidden)?|404(?: not found)?|access denied|forbidden|page not found|just a moment|verify (?:that )?you are human|sign in|log in|login|登录|请登录|访问受限|页面不存在)(?:\s*[.!…。]*\s*$|\s*[|:：–—-])/i
              const accountPath = /(?:^|\/)(?:login|log-in|signin|sign-in|auth)(?:\/|$)/i
              const blocked = gate.test(titleText) || blockedTitle.test(titleText) || accountPath.test(new URL(pageURL).pathname)
                || [...document.querySelectorAll('div,section,span,p,h1,h2,a,[role="alert"],[role="dialog"],[aria-modal="true"],form,.paywall')].some(e => {
                  const value = clean(e.textContent)
                  return value.length <= 240 && (gate.test(value) ||
                    (e.matches('h1,h2,[role="alert"]') && blockedTitle.test(value))) && visible(e)
                })
                || [...live.querySelectorAll('input[type="password"]')].some(visible)
              // Only the beginning of a paid article is public. A note in the middle of the text is an advertisement.
              const offer = /keep\s+reading|continue\s+reading|finish\s+this\s+article|already\s+a\s+(?:subscriber|member)|subscribe(?:rs?)?\s+(?:to|only)|(?:订阅|付费|会员|登录)后?.{0,6}(?:阅读|查看|解锁)|阅读全文/i
              const paid = wantsArticle && [...live.querySelectorAll('[class*="paywall" i],[id*="paywall" i]')].some(e => {
                const value = clean(e.textContent)
                if (!value || value.length > 2000 || !offer.test(value) || !visible(e)) return false
                const texts = [...live.querySelectorAll('p')].filter(p => !e.contains(p) && !p.closest('[class*="comment" i],[id*="comment" i],footer,aside'))
                const size = list => list.reduce((sum,p) => sum + clean(p.textContent).length, 0)
                const after = size(texts.filter(p => e.compareDocumentPosition(p) & Node.DOCUMENT_POSITION_FOLLOWING))
                return size(texts) > 0 && after*3 <= size(texts)
              })
              if (paid) return ['', '', '', '网页只公开了文章的开头，其余部分需要订阅。请打开原网页阅读，或手动粘贴。']
              if (blocked) return ['', '', '', '网页要求登录、订阅或验证，或页面不可用。请核对原网页。']
              const placeholder = /^(?:(?:please\s+)?(?:loading(?: (?:page|content|article|image))?|wait|enable javascript(?: to (?:continue|view this page))?)|载入中|加载中|请稍候|暂无内容|正在(?:载入|加载)|没有(?:正文|内容))[\s.。…!！]*$/i
              const loading = live.matches('[aria-busy="true"]') ||
                [...live.querySelectorAll('h1,h2,h3,button,[role="status"],[aria-busy="true"]')].some(e =>
                  (e.matches('[aria-busy="true"]') || placeholder.test(clean(e.textContent))) && visible(e))
              if (loading || placeholder.test(titleText)) return [titleText, '', '', '']
              const d = document.body.cloneNode(true)
              // Older web views know neither :has() nor at().
              for (const e of d.querySelectorAll('aside')) if (!e.querySelector('address')) e.remove()
              d.querySelectorAll('style,script,noscript,template,nav,footer,form,button,label[role="button"],[hidden],[inert],[aria-hidden="true"],[role="navigation"],[role="dialog"],.advertisement,.cookie-banner,.share,.mw-editsection,.mw-cite-backlink').forEach(e=>e.remove())
              const widest = d.querySelectorAll('article').length>1 ? (d.querySelector('main') || d)
                : [...d.querySelectorAll(candidates)].sort((a,b)=>b.textContent.length-a.textContent.length)[0] || d
              const teaser = /^(?:read more|continue reading(?: on .+)?|阅读原文|阅读全文|继续阅读|查看全文)[\s.。…»›!！]*$/i
              const teased = e => {
                const tail = [...e.querySelectorAll('a[href]')].slice(-1)[0]
                if (!tail || !teaser.test(clean(tail.textContent)) || !clean(e.textContent).endsWith(clean(tail.textContent))) return false
                // A different, identifiable post on the same publication is further reading.
                // Keep ambiguous destinations, sign-in links and same-post tracking links gated.
                try {
                  const here = new URL(pageURL), next = new URL(tail.getAttribute('href'), here)
                  const slug = u => /^\/p\/([a-z0-9_-]+)\/?$/i.exec(u.pathname)?.[1]?.toLowerCase()
                  if (next.origin === here.origin && slug(here) && slug(next) && slug(here) !== slug(next)) return false
                } catch {}
                return true
              }
              // A heading that leads to the front page is the name of the site.
              const isSiteName = e => [...e.querySelectorAll('a[href]')].some(a => {
                try { const u = new URL(a.getAttribute('href'),pageURL); return u.pathname === '/' && !u.search && !u.hash } catch {return false}
              })
              const headingOf = e => clean([...e.querySelectorAll('h1')].find(h => !isSiteName(h))?.textContent || '')
              const heading = headingOf(widest)
              // Cleaning may remove the link that shows this is only an excerpt.
              const wasTeased = teased(widest)
              const pick = wantsArticle && articleOf(d) || widest
              // Some pages add the name of the site to the name of the window.
              const declared = clean(document.querySelector('meta[property="og:title"]')?.getAttribute('content') || '')
              const title = headingOf(pick) || heading || (declared && titleText.startsWith(declared) ? declared : titleText)
              const content = pick.cloneNode(true)
              content.querySelectorAll('header,h1,h2,h3,h4,h5,h6,a').forEach(e=>e.remove())
              const prose = clean(content.textContent)
              let base = pageURL
              try {
                const declared = document.querySelector('base[href]')?.getAttribute('href')
                const resolved = declared && new URL(declared,pageURL)
                if (resolved && resolved.origin === new URL(pageURL).origin && !resolved.username && !resolved.password) base = resolved.href
              } catch {}
              const link = (s,plain) => {
                // An authenticated document can embed temporary access in paths as well as query strings.
                if (privateSession) return ''
                if (!s || !s.trim()) return ''
                try {
                  const u = new URL(s,base)
                  return (u.protocol === 'https:' || plain && u.protocol === 'http:') && !u.username && !u.password ? u.href : ''
                } catch {return ''}
              }
              const bestSrcset = value => {
                let best = '', score = 0
                // CDN transform paths can contain commas.
                for (const candidate of value.split(/,\s+/)) {
                  const [address, descriptor = ''] = candidate.trim().split(/\s+/)
                  if (!address || /^data:/i.test(address) || !link(address)) continue
                  const size = /^[0-9]+(?:\.[0-9]+)?[wx]$/.test(descriptor) ? Number(descriptor.slice(0,-1)) : 1
                  if (Number.isFinite(size) && size > score) { best = address; score = size }
                }
                return best
              }
              const pictureSelector = 'img,[data-src][class]'
              const picture = e => e.tagName === 'IMG' || e.matches('[data-src][class]') &&
                /image|img|picture|photo/i.test(e.getAttribute('class') || '') &&
                !/avatar|byline|author-info|author-card|news__source/i.test(e.getAttribute('class') || '') &&
                !e.querySelector('img')
              const source = e => {
                const late = (e.getAttribute('data-src') || '').trim(), now = (e.getAttribute('src') || '').trim()
                const regular = /^(?:https?:)?\/\//i.test(late) || !/^https:\/\//i.test(now) ? [late,now] : [now,late]
                return regular.find(s => s && !/^data:/i.test(s) && link(s)) ||
                  bestSrcset(e.getAttribute('srcset') || '') || bestSrcset(e.getAttribute('data-srcset') || '')
              }
              const links = [...pick.querySelectorAll('a[href]')]
              const linkList = links.some(e => link(e.getAttribute('href')))
              const image = widest.matches(candidates) && [...pick.querySelectorAll(pictureSelector)].some(e =>
                picture(e) && !placeholder.test(clean(e.alt || '')) && link(source(e)))
              if (placeholder.test(prose) || blockedTitle.test(prose)) return [title, '', '', '']
              // A long article can end with previews of others.
              const endsInTeaser = (wasTeased || teased(pick)) && prose.length < 2000
              const text = prose && /[\p{L}\p{N}]/u.test(prose) && !teaser.test(prose)
              if (!text && !image && !linkList) return [title, '', '', '']
              // Brackets inside the name of a link would end it early. Those of a picture belong there.
              const named = s => s.includes('](') ? s : s.replace(/\[/g,'（').replace(/\]/g,'）')
              // The page holds a formula twice, as signs to be shown and as its source. Only the source is kept.
              const tex = m => (m.getAttribute('alttext') || m.querySelector('annotation[encoding="application/x-tex"]')?.textContent || '')
                .replace(/%\s*\n/g,'').replace(/\s+/g,' ').trim()
              const formula = m => {
                const source = tex(m)
                if (!source || source.length > 1500 || /[$\uE000\uE001]/.test(source)) {
                  const signs = m.cloneNode(true)
                  signs.querySelectorAll('annotation,annotation-xml').forEach(e => e.remove())
                  return clean(signs.textContent)
                }
                if (m.getAttribute('display') === 'block' && !m.closest('table')) return '\n\n$$'+source+'$$\n\n'
                // A single letter or number needs no typesetting.
                if (!/[\\^_={}]/.test(source)) return source
                return '\uE000'+(m.closest('table') ? source.replace(/\\\|/g,'\\Vert ').replace(/\|/g,'\\vert ') : source)+'\uE001'
              }
              // The number of an equation stands in a cell of its own.
              const equation = row => {
                const source = [...row.querySelectorAll('math')].map(tex).join(' ').trim()
                const number = clean(row.querySelector('.ltx_tag_equation')?.textContent || '').replace(/^\(|\)$/g,'')
                return source && !source.includes('$') ? '\n\n$$'+source+(/^[\w.]{1,12}$/.test(number) ? '\\tag{'+number+'}' : '')+'$$\n\n' : '\n\n'+clean(row.textContent)+'\n\n'
              }
              const render = n => {
                if(n.nodeType===3) return n.textContent.replace(/\s+/g,' ')
                if(n.nodeType!==1) return ''
                const t=n.tagName, body=()=>{
                  const nodes = Array.from(n.childNodes), parts = nodes.map(render)
                  // HTML indentation between an image and its neighbours is not a Markdown paragraph.
                  const imageBlock = part => part?.startsWith('\n\n![')
                  return parts.filter((part,i) => nodes[i].nodeType !== 3 ||
                    part.trim() || !(imageBlock(parts[i-1]) || imageBlock(parts[i+1]))).join('').trim()
                }
                if(t==='math'&&wantsArticle)return formula(n)
                if(t==='PRE')return '\n\n```\n'+n.textContent+'\n```\n\n'
                if(t==='CODE')return '`'+body()+'`'
                if(t==='BR')return '\n'
                if(picture(n)){
                  const src=link(source(n)), alt=(n.getAttribute('alt')||'').replace(/[\[\]\s]+/g,' ').trim()
                  if(src)return '\n\n!['+alt+'](<'+src+'>)\n\n'+(t==='IMG'?'':body())
                  if(t==='IMG')return ''
                }
                if(t==='A'&&n.hasAttribute('href')&&link(n.getAttribute('href'),wantsArticle)) {
                  const text = body(), end = '](<'+link(n.getAttribute('href'),wantsArticle)+'>)'
                  if (!wantsArticle) return '['+text+end
                  // The way back from a note, and the marks that lead to it. Inside Spark both lead nowhere.
                  if (n.matches('.footnote-backref,.footnote-back,.reversefootnote,[role="doc-backlink"]')) return ''
                  const at = link(n.getAttribute('href'),true).split('#')
                  if (at.length > 1 && at[0] === pageURL.split('#')[0]) return text
                  // Buttons in a row are separate links.
                  if (!/\n/.test(text)) return !text ? '' : n.querySelector('div,p') ? '\n\n['+named(text)+end+'\n\n' : '['+named(text)+end
                  // A link can't go across paragraphs, so its pictures and its words are written apart.
                  const picture = /!\[[^\]]*\]\(<[^>]*>\)/g
                  const words = clean(text.replace(picture,'').split('\n').map(s => s.trim().replace(/^(?:#{1,6}|>|-)\s+/,'')).join(' '))
                  return '\n\n'+[...(text.match(picture) || []),...(words ? ['['+named(words)+end] : [])].join('\n\n')+'\n\n'
                }
                if(t==='TABLE'&&wantsArticle&&n.matches('.ltx_equation,.ltx_equationgroup,.ltx_eqn_table'))return [...n.rows].map(equation).join('')
                if(t==='TABLE')return '\n\n'+Array.from(n.rows,(r,i)=>'| '+Array.from(r.cells,c=>(wantsArticle?clean(Array.from(c.childNodes,render).join('')):c.textContent.trim()).replace(/\|/g,'\\|')).join(' | ')+' |'+(i?'':'\n|'+'---|'.repeat(r.cells.length))).join('\n')+'\n\n'
                if(t==='LI') {
                  const list = n.parentElement
                  if (!wantsArticle || list?.tagName !== 'OL') return '\n- '+body()
                  const start = parseInt(list.getAttribute('start') || '1',10) || 1
                  return '\n'+(start+[...list.children].filter(e => e.tagName === 'LI').indexOf(n))+'. '+body()
                }
                if(t==='DT'||t==='DD')return '\n'+body()+'\n'
                if(t==='BLOCKQUOTE')return '\n\n> '+body().replace(/\n/g,'\n> ')+'\n\n'
                if(/^H[1-6]$/.test(t))return clean(n.textContent)===title?'':'\n\n'+'#'.repeat(+t[1])+' '+body()+'\n\n'
                if(/^(?:STRONG|B|EM|I)$/.test(t)) {
                  const text = body(), mark = t==='STRONG'||t==='B' ? '**' : '*'
                  return text ? mark+text+mark : ''
                }
                if(/^(DIV|SECTION|P|UL|OL|FIGURE|FIGCAPTION)$/.test(t))return '\n\n'+body()+'\n\n'
                return body()
              }
              let markdown = render(pick).replace(/\n{3,}/g,'\n\n').trim()
              // Some pages hold the same text once for each screen size.
              if (wantsArticle) markdown = markdown.split('\n\n').filter((part,i,all) => part.length < 40 || part !== all[i-1]).join('\n\n')
              // A dollar sign next to a number means money.
              markdown = markdown.replace(/\uE000([^\uE001]*)\uE001/g,(all,source,at,whole) =>
                /[\d$\uE001]/.test(whole[at-1] || '') || /[\d$\uE000]/.test(whole[at+all.length] || '') ? '\\('+source+'\\)' : '$'+source+'$')
              if (markdown.length > 2000000) return ['', '', '', '网页正文过大，请手动选择需要的内容。']
              let author = '', published = ''
              try { [author,published] = facts() } catch {}
              return [title.slice(0,500),markdown,(text || image) && !endsInTeaser ? 'body' : 'links','',author,published]
            }
            """#
}
