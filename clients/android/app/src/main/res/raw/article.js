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
