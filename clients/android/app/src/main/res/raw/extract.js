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
  const d = visibleCopy(document.body)
  if (!d) return []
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
    if (!s || !s.trim() || !publicLink(s)) return ''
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
      if(t==='IMG')return '〔图片未保存〕'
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
