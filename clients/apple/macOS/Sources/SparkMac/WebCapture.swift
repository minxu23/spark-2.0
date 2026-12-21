import WebKit

@MainActor final class WebCapture:NSObject, WKNavigationDelegate {
    struct Page { let title:String; let markdown:String; let url:URL }
    private var failure:Error?
    private var finished = false
    private var origin:URL?
    private var fixtureMode = false

    private static let resourceRules = #"""
    [
      {"trigger":{"url-filter":".*","resource-type":["image"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https?://","load-type":["third-party"]},"action":{"type":"block"}}
    ]
    """#
    private static let resourcePolicy = Task { @MainActor in
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SparkWebCapture-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        guard let store = WKContentRuleListStore(url:folder) else {
            throw LibraryWriter.Failure("无法启用网页资源拦截，可手动粘贴正文。")
        }
        let rules:WKContentRuleList = try await withCheckedThrowingContinuation { completion in
            store.compileContentRuleList(forIdentifier:"CaptureResources",encodedContentRuleList:resourceRules) { rules,error in
                if let rules {completion.resume(returning:rules)}
                else {completion.resume(throwing:error ?? LibraryWriter.Failure("无法启用网页资源拦截，可手动粘贴正文。"))}
            }
        }
        return rules
    }

    static func configuration() async throws -> WKWebViewConfiguration {
        let rules = try await resourcePolicy.value
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(rules)
        return config
    }

    static func allows(_ url:URL,from origin:URL) -> Bool {
        guard LocalTasks.valid(url), let source=origin.host?.lowercased(), let host=url.host?.lowercased(),
              (url.port ?? 443) == (origin.port ?? 443) else {return false}
        return host == source || host == "www."+source || "www."+host == source
    }
    func webView(_ webView:WKWebView, decidePolicyFor response:WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else {return .cancel}
        if fixtureMode {return response.response.url?.absoluteString == "about:blank" ? .allow : .cancel}
        guard let http=response.response as? HTTPURLResponse, let origin, let url=http.url,
              Self.allows(url,from:origin), (200..<300).contains(http.statusCode),
              ["text/html","application/xhtml+xml"].contains(http.mimeType?.lowercased() ?? "") else {
            failure=LibraryWriter.Failure("网页未成功加载，可能需要登录，或已跳转到其他网站。请检查地址或手动粘贴。")
            return .cancel
        }
        return .allow
    }
    private var hops = 0
    func webView(_ webView:WKWebView, decidePolicyFor action:WKNavigationAction) async -> WKNavigationActionPolicy {
        if fixtureMode {
            return action.targetFrame?.isMainFrame == true && action.request.url?.absoluteString == "about:blank"
                ? .allow : .cancel
        }
        guard action.targetFrame?.isMainFrame == true, let url = action.request.url, LocalTasks.valid(url),
              action.request.httpMethod == "GET", hops < 8,
              let origin, Self.allows(url,from:origin) else {
            if action.targetFrame?.isMainFrame == true { failure = URLError(.unsupportedURL) }
            return .cancel
        }
        hops += 1
        return .allow
    }
    func webView(_ view:WKWebView,didFinish navigation:WKNavigation!) { finished = true }
    func webView(_ view:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { if failure == nil {failure = error} }
    func webView(_ view:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { if failure == nil {failure = error} }
    func capture(_ url:URL, requiresBody:Bool = false, fixture:String? = nil) async throws -> Page {
        guard LocalTasks.valid(url) else { throw URLError(.badURL) }
        guard fixture != nil || ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] != "1" else {
            throw LibraryWriter.Failure("当前运行环境暂停了网页读取，可手动粘贴正文。")
        }
        let config = try await Self.configuration()
        try Task.checkCancellation()
        let view = WKWebView(frame:CGRect(x:0,y:0,width:1280,height:900),configuration:config)
        origin = url
        fixtureMode = fixture != nil
        hops=0; failure=nil; finished=false
        view.customUserAgent = "Spark/1.0"
        view.navigationDelegate = self
        defer { view.stopLoading(); view.navigationDelegate = nil }
        if let fixture {
            let offline = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; form-action 'none'">"#
            view.loadHTMLString(offline+fixture,baseURL:nil)
        } else { view.load(URLRequest(url:url,timeoutInterval:22)) }
        var last:[String] = [], stable = 0
        for i in 0..<100 {
            try await Task.sleep(for:.milliseconds(300))
            if let failure { throw failure }
            guard finished || i > 30 else { continue }
            guard let finalURL = fixtureMode ? url : view.url, Self.allows(finalURL,from:url) else {continue}
            let values: [String] = try await withCheckedThrowingContinuation { completion in
                view.callAsyncJavaScript("return ("+Self.extract+")(pageURL)",
                    arguments:["pageURL":finalURL.absoluteString],in:nil,in:.defaultClient) { result in
                    completion.resume(with:result.map { $0 as? [String] ?? [] })
                }
            }
            try Task.checkCancellation()
            if let failure {throw failure}
            guard values.count == 4, fixtureMode || view.url == finalURL else {continue}
            let snapshot = values + [finalURL.absoluteString]
            stable = last == snapshot ? stable+1 : 0
            last = snapshot
            guard stable >= 4 && i >= 10 else {continue}
            if !values[3].isEmpty {throw LibraryWriter.Failure(values[3])}
            if !values[1].isEmpty && (!requiresBody || values[2] == "body") {
                return Page(title:values[0],markdown:values[1],url:finalURL)
            }
        }
        throw LibraryWriter.Failure("未提取到可读正文。请检查原网页，或手动粘贴。")
    }

    private static let extract = #"""
            pageURL => {
              if (!document.body) return []
              const candidates = 'article,main,[role="main"],.post-content,.entry-content,.article-body'
              const live = document.querySelector('article,.post-content,.entry-content,.article-body')
                || document.querySelector('main,[role="main"]') || document.body
              const clean = s => s.replace(/\s+/g,' ').trim()
              const titleText = clean(document.title)
              const visible = e => e.getClientRects().length && getComputedStyle(e).visibility !== 'hidden'
              const gate = /(?:sign in|log in|login|subscribe|register)\s+(?:now\s+)?to\s+(?:continue|read|view|access)|(?:please\s+)?(?:sign in|log in)\s+to\s+your account|(?:请)?(?:登录|登陆|注册|订阅|付费)\s*后\s*(?:继续\s*)?(?:阅读|查看)|仅限(?:付费)?会员|请完成.{0,8}验证/i
              const blockedTitle = /^(?:403(?: forbidden)?|404(?: not found)?|access denied|forbidden|page not found|just a moment|verify (?:that )?you are human|sign in|log in|login|登录|请登录|访问受限|页面不存在)(?:\s*[.!…。]*\s*$|\s*[|:：–—-])/i
              const accountPath = /(?:^|\/)(?:login|log-in|signin|sign-in|auth)(?:\/|$)/i
              const blocked = gate.test(titleText) || blockedTitle.test(titleText) || accountPath.test(new URL(pageURL).pathname)
                || [...document.querySelectorAll('div,section,span,p,h1,h2,a,[role="alert"],[role="dialog"],[aria-modal="true"],form,.paywall')].some(e => {
                  const value = clean(e.textContent)
                  return value.length <= 240 && (gate.test(value) ||
                    (e.matches('h1,h2,[role="alert"]') && blockedTitle.test(value))) && visible(e)
                })
                || [...live.querySelectorAll('input[type="password"]')].some(visible)
              if (blocked) return ['', '', '', '网页要求登录、订阅或验证，或页面不可用。请核对原网页。']
              const placeholder = /^(?:(?:please\s+)?(?:loading(?: (?:page|content|article|image))?|wait|enable javascript(?: to (?:continue|view this page))?)|载入中|加载中|请稍候|暂无内容|正在(?:载入|加载)|没有(?:正文|内容))[\s.。…!！]*$/i
              const loading = live.matches('[aria-busy="true"]') ||
                [...live.querySelectorAll('h1,h2,h3,button,[role="status"],[aria-busy="true"]')].some(e =>
                  (e.matches('[aria-busy="true"]') || placeholder.test(clean(e.textContent))) && visible(e))
              if (loading || placeholder.test(titleText)) return [titleText, '', '', '']
              const d = document.body.cloneNode(true)
              d.querySelectorAll('style,script,noscript,template,nav,aside,footer,form,button,[hidden],[inert],[aria-hidden="true"],[role="navigation"],[role="dialog"],.advertisement,.cookie-banner,.share').forEach(e=>e.remove())
              const pick = d.querySelectorAll('article').length>1 ? (d.querySelector('main') || d)
                : [...d.querySelectorAll(candidates)].sort((a,b)=>b.textContent.length-a.textContent.length)[0] || d
              const title = clean(pick.querySelector('h1')?.textContent || titleText)
              const content = pick.cloneNode(true)
              content.querySelectorAll('header,h1,h2,h3,h4,h5,h6,a').forEach(e=>e.remove())
              const prose = clean(content.textContent)
              const teaser = /^(?:read more|continue reading(?: on .+)?|阅读原文|阅读全文|继续阅读|查看全文)[\s.。…»›!！]*$/i
              let base = pageURL
              try {
                const declared = document.querySelector('base[href]')?.getAttribute('href')
                const resolved = declared && new URL(declared,pageURL)
                if (resolved && resolved.origin === new URL(pageURL).origin && !resolved.username && !resolved.password) base = resolved.href
              } catch {}
              const link = s => {
                if (!s || !s.trim()) return ''
                try {
                  const u = new URL(s,base)
                  return u.protocol === 'https:' && !u.username && !u.password ? u.href : ''
                } catch {return ''}
              }
              const links = [...pick.querySelectorAll('a[href]')]
              const linkList = links.some(e => link(e.getAttribute('href')))
              const image = pick.matches(candidates) && [...pick.querySelectorAll('img')].some(e =>
                !placeholder.test(clean(e.alt || '')) && link(e.dataset.src || e.getAttribute('src')))
              if (placeholder.test(prose) || blockedTitle.test(prose)) return [title, '', '', '']
              const tail = links.at(-1)
              const endsInTeaser = tail && teaser.test(clean(tail.textContent)) && clean(pick.textContent).endsWith(clean(tail.textContent))
              const text = prose && /[\p{L}\p{N}]/u.test(prose) && !teaser.test(prose)
              if (!text && !image && !linkList) return [title, '', '', '']
              const render = n => {
                if(n.nodeType===3) return n.textContent.replace(/\s+/g,' ')
                if(n.nodeType!==1) return ''
                const t=n.tagName, body=()=>Array.from(n.childNodes,render).join('').trim()
                if(t==='PRE')return '\n\n```\n'+n.textContent+'\n```\n\n'
                if(t==='CODE')return '`'+body()+'`'
                if(t==='BR')return '\n'
                if(t==='IMG'){let src=link(n.dataset.src||n.getAttribute('src')||'');return src?'\n\n!['+(n.alt||'')+'](<'+src+'>)\n\n':''}
                if(t==='A'&&n.hasAttribute('href')&&link(n.getAttribute('href')))return '['+body()+'](<'+link(n.getAttribute('href'))+'>)'
                if(t==='TABLE')return '\n\n'+Array.from(n.rows,(r,i)=>'| '+Array.from(r.cells,c=>c.textContent.trim().replace(/\|/g,'\\|')).join(' | ')+' |'+(i?'':'\n|'+'---|'.repeat(r.cells.length))).join('\n')+'\n\n'
                if(t==='LI')return '\n- '+body()
                if(t==='BLOCKQUOTE')return '\n\n> '+body().replace(/\n/g,'\n> ')+'\n\n'
                if(/^H[1-6]$/.test(t))return clean(n.textContent)===title?'':'\n\n'+'#'.repeat(+t[1])+' '+body()+'\n\n'
                if(t==='STRONG'||t==='B')return '**'+body()+'**'
                if(t==='EM'||t==='I')return '*'+body()+'*'
                if(/^(DIV|SECTION|P|UL|OL|FIGURE|FIGCAPTION)$/.test(t))return '\n\n'+body()+'\n\n'
                return body()
              }
              const markdown = render(pick).replace(/\n{3,}/g,'\n\n').trim()
              if (markdown.length > 2000000) return ['', '', '', '网页正文过大，请手动选择需要的内容。']
              return [title.slice(0,500),markdown,(text || image) && !endsInTeaser ? 'body' : 'links','']
            }
            """#
}
