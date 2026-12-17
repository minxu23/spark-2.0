import WebKit

@MainActor final class WebCapture:NSObject, WKNavigationDelegate {
    struct Page { let title:String; let markdown:String; let url:URL }
    private var failure:Error?
    private var finished = false
    private var origin:URL?
    static func allows(_ url:URL,from origin:URL) -> Bool {
        guard LocalTasks.valid(url), let source=origin.host?.lowercased(), let host=url.host?.lowercased(),
              (url.port ?? 443) == (origin.port ?? 443) else {return false}
        return host == source || host == "www."+source || "www."+host == source
    }
    func webView(_ webView:WKWebView, decidePolicyFor response:WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else {return .cancel}
        if let http=response.response as? HTTPURLResponse {
            guard let origin, let url=http.url, Self.allows(url,from:origin), (200..<300).contains(http.statusCode) else {
                failure=LibraryWriter.Failure("页面跳转到其他网站或未成功加载，请检查地址或手动粘贴正文。")
                return .cancel
            }
        }
        return .allow
    }
    private var hops = 0
    func webView(_ webView:WKWebView, decidePolicyFor action:WKNavigationAction) async -> WKNavigationActionPolicy {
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
    func webView(_ view:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { failure = error }
    func webView(_ view:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { failure = error }
    func capture(_ url:URL, fixture:String? = nil) async throws -> Page {
        guard LocalTasks.valid(url) else { throw URLError(.badURL) }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame:CGRect(x:0,y:0,width:1280,height:900),configuration:config)
        origin = url
        hops=0; failure=nil; finished=false
        view.customUserAgent = "Spark/1.0"
        view.navigationDelegate = self
        defer { view.stopLoading(); view.navigationDelegate = nil }
        if let fixture { view.loadHTMLString(fixture,baseURL:url) }
        else { view.load(URLRequest(url:url,timeoutInterval:22)) }
        var last = "", stable = 0
        for i in 0..<100 {
            try await Task.sleep(for:.milliseconds(300))
            if let failure { throw failure }
            guard finished || i > 30 else { continue }
            let js = #"""
            (() => {
              const d = document.body.cloneNode(true)
              d.querySelectorAll('style,script,noscript,nav,aside,footer,form,button,[hidden],[aria-hidden="true"],[role="navigation"],[role="dialog"],.advertisement,.cookie-banner,.share').forEach(e=>e.remove())
              const pick = d.querySelectorAll('article').length>1 ? (d.querySelector('main') || d) : [...d.querySelectorAll('article,main,[role="main"],.post-content,.entry-content,.article-body')].sort((a,b)=>b.textContent.length-a.textContent.length)[0] || d
              const title = (pick.querySelector('h1')?.textContent || document.title).trim()
              const link = s => {if(!s)return '';try {const u=new URL(s,document.baseURI);return u.protocol==='https:' ? u.href : ''}catch{return ''}}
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
                if(/^H[1-6]$/.test(t))return body()===title?'':'\n\n'+'#'.repeat(+t[1])+' '+body()+'\n\n'
                if(t==='STRONG'||t==='B')return '**'+body()+'**'
                if(t==='EM'||t==='I')return '*'+body()+'*'
                if(/^(DIV|SECTION|P|UL|OL|FIGURE|FIGCAPTION)$/.test(t))return '\n\n'+body()+'\n\n'
                return body()
              }
              return [title,render(pick).replace(/\n{3,}/g,'\n\n').trim().slice(0,2000000)]
            })()
            """#
            let values: [String] = try await withCheckedThrowingContinuation { completion in
                view.evaluateJavaScript(js, in:nil, in:.defaultClient) { result in
                    completion.resume(with: result.map { $0 as? [String] ?? [] })
                }
            }
            guard values.count == 2 else { continue }
            stable = last == values[1] ? stable+1 : 0
            last = values[1]
            if !last.isEmpty && stable >= 4 && i >= 10 {
                return Page(title:values[0],markdown:last,url:view.url ?? url)
            }
        }
        throw LibraryWriter.Failure("未提取到稳定正文，请检查页面权限或手动粘贴。")
    }
}
