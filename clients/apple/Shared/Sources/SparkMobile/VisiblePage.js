// Shared by Safari's preprocessing script and the already open WKWebView.
// Read the live tree only. Detached copies lose both layout and selection boundaries.
function sparkVisiblePage() {
    "use strict";
    const link = {address: "", title: "", author: "", published: "", kind: "link", text: "", images: []};
    const fallback = () => JSON.stringify(link);
    const textLimit = 512 * 1024, imageLimit = 4 * 1024 * 1024, countLimit = 24;
    const sensitive = /token|secret|passwd|password|credential|signature|session|cookie|ticket|nonce|bearer|csrf|xsrf|policy|authorization|accesskey|apikey|privatekey|securitykey|authkey|keypair|^auth|^xamz|^xgoog|^(?:pwd|pass|jwt|sid|ssid|jsessionid|phpsessid|sig|sign|key|code|state|hmac|hashkey|sk|skey|uin|openid|userid|email|expires|exp|sas|ossaccesskeyid|hdnts|hdnea|wstime|wssecret|authkey)$/i;
    const credential = /(?:\b(?:Bearer|Basic)\s+[\w.+/~=-]{8,}|\beyJ[\w-]+\.[\w-]+\.[\w-]+|\b(?:sk-[\w-]{12,}|gh[pousr]_[\w-]{12,}|AKIA[A-Z0-9]{16})|(?:password|passwd|cookie|authorization|(?:access|refresh|id)?[_-]?token|api[_-]?key|secret|session(?:id)?|密码|口令|密钥)\s*["']?\s*[:=：]\s*\S)/i;
    function secret(value) {
        // Include encoded/nested parameters in redirect and CDN URLs.
        for (let i = 0; i < 4; i++) {
            if (credential.test(value) || /\/\/[^/\s?#]*@/.test(value) ||
                /(?:^|[\/;?&#])(?:token|session|auth|signature|password|secret|key|sig)\//i.test(value)) return true;
            for (const m of value.matchAll(/(?:^|[?&;#])([^?&;#=]{1,128})=/g)) {
                if (sensitive.test(m[1].replace(/[^a-z0-9]/gi, "")) ||
                    /(?:^|[-_.])(?:sig|sign|auth|key|sid|pass|jwt|hmac|digest|mac)(?:$|[-_.])/i.test(m[1])) return true;
            }
            if (!/%[\da-f]{2}/i.test(value)) return false;
            try { value = decodeURIComponent(value); } catch (_) { return true; }
        }
        return true;
    }
    const clean = s => (s || "").replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f\u200b\u202a-\u202e\u2066-\u2069]/g, "").replace(/\s+/g, " ").trim();
    const unsafeText = s => credential.test(s) ||
        (s.match(/(?:(?:https?:)?\/\/|[?&#])[^\s<>]+/gi) || []).some(secret);
    const gate = /(?:sign in|log in|login|subscribe|register)\s+(?:now\s+)?to\s+(?:continue|read|view|access)|verify (?:that )?you are human|(?:登录|登陆|注册|订阅|付费|开通会员).{0,8}(?:阅读|查看|解锁|访问|继续)|(?:阅读|查看)全文.{0,8}(?:登录|订阅|付费)|仅限(?:付费)?会员|请完成.{0,8}验证|环境异常|完成验证后即可继续访问/i;
    const blocked = /^(?:40[134]|50[023]|access denied|forbidden|page not found|just a moment|sign in|log in|login|(?:请先?|扫码)?登录|访问受限|页面不存在|该内容已被删除|安全验证)(?:$|[\s.!…。|:：–—-])/i;
    const pending = /^(?:loading(?: more| article)?|read more|continue reading|加载中|正在加载|加载更多|展开全文|查看全文|阅读全文|继续阅读|下拉加载更多|点击加载更多|暂无内容)[\s.。…»›!！]*$/i;

    try {
        const page = new URL(document.location.href);
        if (page.protocol !== "https:" || page.username || page.password || secret(page.pathname)) return fallback();
        // Do not lose the article ID next to a login parameter.
        page.search = page.search.slice(1).split("&").filter(pair => pair && !pair.includes(";") && !secret(pair)).join("&");
        if (secret(page.hash)) page.hash = "";
        if (page.href.length > 4000 || !document.body) return fallback();
        link.address = page.href;
        const title = clean(document.title);
        if (blocked.test(title) || gate.test(title) || /\/(?:login|log-in|sign-?in|captcha|oauth2?)(?:\/|$)/i.test(page.pathname)) return fallback();
        if (title.length <= 500 && !unsafeText(title)) link.title = title;

        function resolve(raw) {
            if (!raw || raw.length > 4000 || /[\\\x00-\x1f\x7f]/.test(raw)) return null;
            try { return new URL(raw, document.baseURI); } catch (_) { return null; }
        }
        function external(url) {
            if (!url || url.protocol !== "https:" || url.username || url.password ||
                url.href.length > 2000 || secret(url.href)) return "";
            const host = url.hostname.replace(/\.$/, "");
            if (!host.includes(".") || host.includes(":") ||
                /(?:^|\.)(?:local|localhost|internal|home\.arpa|lan|invalid)$/.test(host) ||
                /^(?:0|10|127|169\.254|192\.168|172\.(?:1[6-9]|2\d|3[01])|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])|22[4-9]|2[3-5]\d)\./.test(host)) return "";
            return url.href.replace(/[!\[\]|`]/g, c => "%" + c.charCodeAt(0).toString(16).toUpperCase());
        }

        const selection = window.getSelection();
        const range = selection && !selection.isCollapsed && selection.rangeCount ? selection.getRangeAt(0) : null;
        if (document.activeElement?.matches("input,textarea,[contenteditable=true],[role=textbox]")) return fallback();
        let partial = document.readyState === "loading";
        const omit = "head,script,noscript,style,template,iframe,object,embed,svg,canvas,video,audio,nav,aside,footer,menu,form,fieldset,label,input,textarea,select,option,button,output,dialog,[popover],[aria-modal=true],[contenteditable]:not([contenteditable=false]),[role=navigation],[role=banner],[role=contentinfo],[role=search],[role=form],[role=dialog],[role=alertdialog],[role=menu],[role=toolbar],[role=button],[role=textbox],mp-common-profile";
        const noise = /(?:^|[\s_-])(?:nav(?:bar|igation)?|menu|breadcrumb[s]?|sidebar|toolbar|share|sharing|related|recommendations?|comments?|advert(?:isement)?|ads?|promo|cookie|login|log-in|signin|sign-in|auth|password|credentials?|paywall|subscribe|popup|modal|overlay|dialog|captcha|sr-only|visually-hidden|screen-reader-text|hidden|teaser|excerpt|summary-card)(?:$|[\s_-])/i;
        const closed = /(?:^|[\s_-])(?:login|log-in|signin|sign-in|password|paywall|captcha)(?:$|[\s_-])/i;
        const layout = new WeakMap();
        // Check all ancestors, including those above an article or a selected range.
        // Document scrolling is allowed. CSS-clipped or masked text is not.
        function shown(e) {
            if (!e) return true;
            if (layout.has(e)) return !!layout.get(e);
            layout.set(e, null);
            const parent = e.parentElement;
            if (!shown(parent) || e.matches("[hidden],[inert],[aria-hidden=true i]") ||
                (parent?.matches("details:not([open])") && e.tagName !== "SUMMARY")) return false;
            const s = getComputedStyle(e);
            if (s.display === "none" || /hidden|collapse/.test(s.visibility) || Number.parseFloat(s.opacity) <= 0.01 ||
                s.contentVisibility === "hidden" || s.clip && s.clip !== "auto" ||
                s.clipPath && s.clipPath !== "none" || /blur\(|opacity\(0(?:%|\.0+)?\)/.test(s.filter) ||
                s.webkitMaskImage && s.webkitMaskImage !== "none" ||
                s.webkitTextSecurity && s.webkitTextSecurity !== "none") return false;
            let clips = parent ? layout.get(parent).clips : [];
            const x = /hidden|clip/.test(s.overflowX), y = /hidden|clip/.test(s.overflowY);
            const inPage = e !== document.body && e !== document.documentElement;
            const box = (x || y) && inPage ? e.getBoundingClientRect() : null;
            // What runs past the side of a box that scrolls, such as a long line of code, can be read there.
            const scrolls = inPage && /auto|scroll/.test(s.overflowX) && e.scrollWidth > e.clientWidth;
            if (scrolls) clips = clips.map(c => ({...c, x: false}));
            layout.set(e, {s, fixed: s.position === "fixed" || !!layout.get(parent)?.fixed,
                scrolls: scrolls || !!layout.get(parent)?.scrolls, clips: box ? clips.concat({box, x, y}) : clips});
            return true;
        }
        function excluded(e) {
            const names = (e.id + " " + e.className).replace(/\boverflow-(?:[xy]-)?hidden\b/g, "");
            // The classes of the page itself tell what it can do, such as WeChat's "comment_feature",
            // not that all of it is a comment. Only a closed page is told by them.
            const page = e === document.body || e === document.documentElement;
            return e.matches(omit) || (page ? closed : noise).test(names) ||
                e.matches(".site-header,.siteHeader,.topbar,.navbar,.user-info,.account-info,.loginBox,.loginModal,.loginPanel,.payWall,.cookie-banner,[autocomplete]");
        }
        function allowed(e) {
            for (let p = e; p; p = p.parentElement) {
                if (excluded(p)) return false;
            }
            return shown(e);
        }
        function painted(node, start, end) {
            const text = node.nodeType === 3, e = text ? node.parentElement : node;
            const {s, clips, fixed, scrolls} = layout.get(e);
            if (text && (parseFloat(s.fontSize) === 0 || [s.color, s.webkitTextFillColor].some(c =>
                c === "transparent" || /rgba\([^)]*,\s*0\)$/.test(c)))) return false;
            const item = text ? document.createRange() : node;
            if (text) { item.setStart(node, start); item.setEnd(node, end); }
            const rects = item.getClientRects();
            if (!rects.length) return false;
            for (const r of rects) {
                if (r.width <= 0 || r.height <= 0 || !scrolls && r.right + window.scrollX <= 0 || r.bottom + window.scrollY <= 0) return false;
                if (fixed && (r.left >= innerWidth || r.top >= innerHeight || r.right <= 0 || r.bottom <= 0)) return false;
                if (!fixed && (!scrolls && r.left >= Math.max(innerWidth, document.documentElement.scrollWidth) ||
                    r.top >= Math.max(innerHeight, document.documentElement.scrollHeight))) return false;
                if (!text && r.width <= 2 && r.height <= 2) return false;
                for (const {box, x, y} of clips) {
                    if ((x && (r.left < box.left - 1 || r.right > box.right + 1)) ||
                        (y && (r.top < box.top - 1 || r.bottom > box.bottom + 1))) {
                        partial = true;
                        return false;
                    }
                }
            }
            return true;
        }
        function words(node, selected) {
            if (node.parentElement.matches("details:not([open])")) return "";
            let start = 0, end = node.length;
            if (selected && range) {
                if (node === range.startContainer) start = range.startOffset;
                if (node === range.endContainer) end = range.endOffset;
            }
            if (end <= start || !painted(node, start, end)) return "";
            return node.data.slice(start, end);
        }
        // Never use Selection.toString(), innerHTML, or a container's textContent.
        function label(e) {
            let value = "";
            function visit(n) {
                if (value.length > 500) return;
                if (n.nodeType === 3) value += words(n, false);
                else if (n.nodeType === 1 && !excluded(n) && shown(n)) {
                    for (const child of n.childNodes) visit(child);
                }
            }
            visit(e);
            return clean(value);
        }
        for (const e of document.querySelectorAll('dialog[open],[aria-modal=true],[role=dialog],[role=alertdialog],input[type=password],.paywall,.login-wall,.login-modal,#login-modal,.login-dialog,.login-mask,.login-overlay,.loginModal,[class*="login-popup"],[class*="paywall-"],[id*="paywall"],.login-required,.signin-wall,.auth-wall')) {
            if (shown(e) && e.getClientRects().length) return fallback();
        }
        const article = '[itemprop="articleBody"],article,.post-content,.entry-content,.article-content,.article-body,.rich_media_content,[role=article]';
        function first(selector) {
            for (const e of document.querySelectorAll(selector)) if (allowed(e)) return e;
            return null;
        }
        let main = first("#js_content") || first(article) || first("main,[role=main],#content,.content");
        // X often places a parent tweet above the requested post. Only use a short
        // post's text when its visible permalink identifies it, or it stands alone.
        const postID = u => u && /^(?:(?:www|m|mobile)\.)?(?:x|twitter)\.com$/i.test(u.hostname)
            ? u.pathname.match(/\/status(?:es)?\/(\d{1,25})(?:\/|$)/)?.[1] : null;
        const wanted = postID(page);
        let tweet = false;
        if (!range && wanted) {
            const posts = [...document.querySelectorAll('article,[role=article]')].filter(allowed);
            const ids = posts.map(post => {
                const time = [...post.querySelectorAll("a[href] time")].find(allowed);
                return time && postID(resolve(time.closest("a").getAttribute("href")));
            });
            main = posts[ids.indexOf(wanted)] || (posts.length === 1 && !ids[0] ? posts[0] : null);
            if (!main) return fallback();
            const words = main.querySelector('[data-testid="tweetText"]');
            if (words && allowed(words) && !main.querySelector('[data-testid="twitterArticleRichTextView"]')) {
                if ([...main.querySelectorAll('[data-testid="tweet-text-show-more-link"]')].some(allowed)) partial = true;
                main = words;
                tweet = true;
            }
        }
        const root = range ? document.body : main || document.body;
        if (!allowed(root)) return fallback();
        if (!range && !main && !first("p,blockquote,pre")) return fallback();
        if (main?.closest('[aria-busy=true],[data-truncated=true],.truncated')) partial = true;
        function fact(selector, max) {
            for (const e of document.querySelectorAll(selector)) {
                if (!allowed(e)) continue;
                const value = label(e);
                if (value && value.length <= max && !unsafeText(value)) return value;
            }
            return "";
        }
        const heading = fact("#activity-name,#js_title,h1,.article-title,.rich_media_title", 500);
        if (blocked.test(heading) || gate.test(heading)) return fallback();
        // WeChat draws the name of the account as a button, which the other rules leave out.
        const account = page.hostname === "mp.weixin.qq.com" ? document.querySelector("a#js_name") : null;
        let author = account && shown(account) ? clean(account.innerText) : "";
        if (author.length > 200 || unsafeText(author)) author = "";
        author ||= fact('#js_name,[rel=author],[itemprop=author],.author,.byline', 200);
        const published = fact('#publish_time,[itemprop=datePublished],.publish-time,.published,time', 80);

        // Keep image tokens out of inline formatting. Embed only after accepting the text.
        const pictures = [];
        function picture(img) {
            const lazy = ["data-src", "data-original", "data-lazy-src", "data-actualsrc", "data-original-src", "data-lazy", "data-url"]
                .map(k => img.getAttribute(k)?.trim()).find(Boolean);
            const srcset = img.getAttribute("data-srcset") || img.getAttribute("data-lazy-srcset");
            const displayed = img.currentSrc && img.complete && img.naturalWidth > 2 && img.naturalHeight > 2;
            const raw = displayed ? img.currentSrc :
                lazy || srcset?.trim().split(/\s+/, 1)[0].replace(/,$/, "") || img.currentSrc || img.getAttribute("src")?.trim();
            if (!raw) return "";
            const data = /^data:/i.test(raw), url = data ? null : resolve(raw);
            // Long signed URLs are still missing pictures, never destinations to fetch.
            if (!data && !(url && /^(?:https:|blob:)$/.test(url.protocol)) &&
                !(raw.length > 4000 && /^(?:https:\/\/|blob:|\/)/i.test(raw))) return "";
            const address = external(url) || "https://spark.invalid/inline/" + (pictures.length + 1);
            const alt = clean(img.getAttribute("alt"));
            const name = alt.length > 300 || unsafeText(alt) ? "" : alt.replace(/[\[\]\\<>`|]/g, " ");
            pictures.push({img, raw, url, address, name});
            return "\n\n\0" + (pictures.length - 1) + "\0\n\n";
        }
        function pixels({img, raw, url}, room) {
            if (!img.complete || !img.naturalWidth || !img.naturalHeight || !img.currentSrc ||
                img.naturalWidth > 8192 || img.naturalHeight > 8192 ||
                img.naturalWidth * img.naturalHeight > 8000000) return "";
            if (!url) {
                if (raw !== img.currentSrc || raw.length > Math.ceil(room / 3) * 4 + 100 ||
                    !/^data:image\/(?:png|jpe?g|gif|webp|avif);base64,/i.test(raw)) return "";
                const base64 = raw.slice(raw.indexOf(",") + 1).replace(/\s/g, "");
                return atob(base64).length <= room ? base64 : "";
            }
            if (url.origin !== page.origin || url.href !== img.currentSrc || url.username || url.password ||
                img.hasAttribute("crossorigin") || /\.svgz?$/i.test(url.pathname)) return "";
            const canvas = document.createElement("canvas");
            try {
                canvas.width = img.naturalWidth;
                canvas.height = img.naturalHeight;
                canvas.getContext("2d").drawImage(img, 0, 0);
                const result = canvas.toDataURL("image/png");
                if (!result.startsWith("data:image/png;base64,")) return "";
                const base64 = result.slice(22);
                return base64.length <= Math.ceil(room / 3) * 4 && atob(base64).length <= room ? base64 : "";
            } finally {
                canvas.width = canvas.height = 0;
            }
        }

        let prose = 0, total = 0, nodes = 0, selectedText = false;
        const block = /^(?:P|DIV|SECTION|ARTICLE|MAIN|HEADER|FIGURE|FIGCAPTION|ADDRESS|DL|DT|DD|CAPTION|DETAILS|SUMMARY)$/;
        const breaks = s => "\n\n" + s.trim() + "\n\n";
        function literal(s) {
            // Escape brackets even across adjacent text nodes. A literal ! immediately
            // before a generated link must not turn it into a picture in PagePictures.
            return s.replace(/[\\`*_\[\]<>|~]/g, "\\$&").replace(/!$/, "&#33;")
                .replace(/^(\s*)([#>+\-]|\d+[.)])(?=\s)/, "$1\\$2");
        }
        function table(e) {
            const rows = [], images = [];
            let caption = "", columns = 0;
            for (const row of e.querySelectorAll("caption,tr")) {
                if (row.closest("table") !== e || !allowed(row)) continue;
                if (row.tagName === "CAPTION") { caption = render(row).trim(); continue; }
                const cells = [];
                for (const cell of row.children) {
                    if (!cell.matches("td,th")) continue;
                    cells.push(render(cell).replace(/\0\d+\0/g, token => { images.push(token); return ""; }).replace(/\s+/g, " ").trim());
                }
                if (cells.some(Boolean)) {
                    columns = Math.max(columns, cells.length);
                    rows.push(cells);
                }
            }
            if (columns * rows.length > textLimit / 3) throw new Error();
            const lines = rows.map(cells => "| " + cells.concat(Array(columns - cells.length).fill("")).join(" | ") + " |");
            if (lines.length) lines.splice(1, 0, "| " + Array(columns).fill("---").join(" | ") + " |");
            return breaks([caption, lines.join("\n"), ...images].filter(Boolean).join("\n\n"));
        }
        function render(n, skipCount = false, pre = false) {
            if (++nodes > 60000) throw new Error();
            if (range && !range.intersectsNode(n)) return "";
            if (n.nodeType === 3) {
                const raw = words(n, true);
                total += raw.length;
                if (total > textLimit) throw new Error();
                const value = clean(raw);
                if (!value) return raw ? " " : "";
                if (gate.test(value) && value.length < 240) { partial = true; return ""; }
                if (pending.test(value)) { partial = true; return ""; }
                if (unsafeText(value)) return "";
                selectedText = true;
                if (!skipCount && !/^(?:摘要|内容简介|summary|abstract)\s*[:：]/i.test(value))
                    prose += value.replace(/[^\p{L}\p{N}]/gu, "").length;
                if (pre) return raw.replace(/\0/g, "").replace(/!\[/g, "! [");
                return (/^\s/.test(raw) ? " " : "") + literal(value) + (/\s$/.test(raw) ? " " : "");
            }
            if (n.nodeType !== 1 || !shown(n)) return "";
            const tag = n.tagName;
            if (n.matches("[aria-busy=true],.loading,.load-more,.read-more,.truncated,[data-truncated=true]")) partial = true;
            if (excluded(n)) {
                // A button often wraps the prompt in another view. Inspect visible
                // labels only for classification, never include them in the article.
                const secrets = "form,fieldset,input,label,textarea,select,output,[contenteditable],[role=textbox],[autocomplete]";
                if (!n.matches(secrets) && !n.querySelector(secrets) &&
                    n.matches("button,[role=button],.subscribe,.login,.signin,.paywall,.payWall,[data-paywall=true],.loginPanel,.read-more")) {
                    const prompt = clean((n.innerText || "").slice(0, 512));
                    if (gate.test(prompt) || pending.test(prompt) ||
                        n.matches(".paywall,.payWall,[data-paywall=true]")) partial = true;
                }
                return "";
            }
            if (!range && tag === "HEADER" && !n.closest(article) && !n.querySelector("h1")) return "";
            if (!range && !main && n !== root && n.parentElement === root && !n.matches("p,section,div,blockquote,figure,table,ol,ul,h1,h2,h3,h4,h5,h6,pre")) return "";
            if (tag === "IMG") return !pre && painted(n) ? picture(n) : "";
            if (tag === "BR") return "\n";
            if (tag === "HR") return "\n\n---\n\n";
            if (tag === "TABLE" && !pre) return table(n);
            const heading = /^H[1-6]$/.test(tag);
            let content = "";
            const ignore = skipCount || heading || tag === "A" || tag === "FIGCAPTION" || tag === "HEADER" ||
                n.matches('.abstract,.summary,.description,.article-summary,.byline,.author,time,[itemprop="description"],[itemprop="author"]');
            for (const child of n.childNodes) content += render(child, ignore, pre || tag === "PRE");
            const t = content.trim();
            if (!t) return content ? " " : "";
            if (!pre && t.length <= 240 && gate.test(t.replace(/[*_]/g, ""))) throw new Error();
            if (pre) return content;
            if (tag === "PRE") return breaks("```\n" + t.replace(/!\[/g, "! [").replace(/^\s*```/gm, "` ``") + "\n```");
            if (tag === "BLOCKQUOTE") return breaks(t.replace(/\n{3,}/g, "\n\n").replace(/^/gm, "> "));
            if (tag === "OL" || tag === "UL") return breaks(t);
            if ((tag === "LI" || heading) && /^\0\d+\0/.test(t)) return breaks(t);
            if (tag === "LI") {
                const list = n.parentElement;
                const marker = list.tagName === "OL" ? (Number(list.getAttribute("start") || 1) + Array.prototype.indexOf.call(list.children, n)) + ". " : "- ";
                return marker + t.replace(/\n/g, "\n  ") + "\n";
            }
            if (heading) return breaks("#".repeat(Number(tag[1])) + " " + t);
            if (block.test(tag)) return breaks(t);
            if (t.includes("\n") || t.includes("\0")) return content;
            const wrap = (a, b) => (content.startsWith(" ") ? " " : "") + a + t + b + (content.endsWith(" ") ? " " : "");
            if (tag === "A") {
                const href = external(resolve(n.getAttribute("href")));
                return href ? wrap("[", "](<" + href + ">)") : content;
            }
            if (tag === "STRONG" || tag === "B") return wrap("**", "**");
            if (tag === "EM" || tag === "I") return wrap("*", "*");
            if (tag === "CODE") return wrap("`", "`");
            return content;
        }
        const body = render(root).replace(/[ \t]+\n/g, "\n").replace(/\n{3,}/g, "\n\n").trim();
        const wechat = page.hostname === "mp.weixin.qq.com" && main && main.id === "js_content";
        if (!body || (!range && prose < (wechat || tweet ? 1 : main ? 20 : 80)) || (range && !selectedText)) return fallback();
        if (unsafeText(body.replace(/[\\*_]/g, "")) || gate.test(body.slice(-240))) return fallback();
        const text = body.replace(/\0(\d+)\0/g, (_, i) => {
            const p = pictures[i];
            return "![" + p.name + "](<" + p.address + ">)";
        });
        // No truncated selections, unbalanced Markdown or orphaned image payloads.
        if (new TextEncoder().encode(text).length > textLimit) return fallback();
        const images = [], seen = new Set();
        let room = imageLimit;
        for (const p of pictures) {
            if (!room || seen.size >= countLimit) break;
            if (seen.has(p.address)) continue;
            seen.add(p.address);
            try {
                const data = pixels(p, room);
                if (data) {
                    room -= atob(data).length;
                    images.push({url: p.address, data});
                }
            } catch (_) { /* Keep the reference even when the canvas is tainted. */ }
        }
        return JSON.stringify({address: link.address, title: heading || link.title, author, published,
            kind: range ? "selection" : partial ? "partial" : "article", text, images});
    } catch (_) {
        return fallback();
    }
}

var ExtensionPreprocessingJS = {
    run: function (args) {
        var spark = '{"address":"","title":"","author":"","published":"","kind":"link","text":"","images":[]}';
        try { spark = sparkVisiblePage(); } catch (_) { /* Return the empty link. */ }
        finally { args.completionFunction({spark: spark}); }
    }
};
