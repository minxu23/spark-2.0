'use strict'
const bridge = payload => window.webkit.messageHandlers.spark.postMessage(payload)
const make = (tag, text, cls) => {
  const el = document.createElement(tag)
  if (text != null) el.textContent = text
  if (cls) el.className = cls
  return el
}
const notes = [], parts = []
let active, landing, ready = false
function jump(id) {
  const target = document.getElementById(id)
  if (!target) return
  document.querySelector('#subtitle-viewer[open]')?.close()
  episode?.reveal(target)
  if (target.closest('.translation-hidden')) {
    setLanguage('both')
    bridge({type:'revealTranslation'})
  }
  target.scrollIntoView({block:'center'})
  active?.classList.remove('focused')
  void target.offsetWidth // Start the wash again on a second jump to the same place.
  target.classList.add('focused')
  active = target
  if (ready && episode && target.getClientRects().length) bridge(spot())
  clearTimeout(landing)
  landing = setTimeout(()=>target.classList.remove('focused'),1600)
}
function appearance(style) {
  for (const [key,value] of Object.entries(style)) document.documentElement.style.setProperty('--'+key,value)
}
const lanes = [0,1,2,3].map(() => Promise.resolve())
let lane = 0
// Names the picture under the pointer, for the menu that Spark adds to.
document.addEventListener('contextmenu', event => {
  const picture = event.target.closest?.('[data-picture]')
  bridge({type:'pictureMenu',part:picture ? Number(picture.dataset.part) : -1,href:picture?.dataset.picture || ''}).catch(()=>{})
}, true)
function attachment(node, href, part, inline) {
  const placeholder = make('span', node.alt || node.textContent || '附件', 'message')
  const name = element => { if (inline) Object.assign(element.dataset,{picture:href,part}) }
  name(placeholder)
  node.replaceWith(placeholder)
  const show = info => {
    if (!info.bytes) throw Error()
    const bytes = Uint8Array.from(atob(info.bytes), c=>c.charCodeAt(0))
    const resource = URL.createObjectURL(new Blob([bytes],{type:info.mime}))
    const kind = info.mime.split('/')[0]
    const media = make(kind === 'image' ? 'img' : kind)
    media.alt = node.alt || node.textContent || ''
    media.controls = true
    media.onerror = () => media.replaceWith(make('span','附件格式暂不支持 · '+media.alt,'message'))
    media.src = resource
    if (kind === 'image') name(media)
    return media
  }
  // Not part of the text, because marks and translations count its characters.
  const notice = text => {
    placeholder.textContent = ''
    placeholder.dataset.notice = (node.alt || '图片') + text
    placeholder.setAttribute('role','img')
    placeholder.setAttribute('aria-label',placeholder.dataset.notice)
  }
  // A picture that 1.0 left on the web. The text does not wait for it, and stays where it is when it comes.
  const fill = async () => {
    try {
      const media = show(await bridge({type:'asset',part,href,inline,fill:true}))
      await media.decode().catch(()=>{})
      const above = placeholder.getBoundingClientRect().bottom < 0, height = document.documentElement.scrollHeight
      placeholder.replaceWith(media)
      if (above) scrollBy(0,document.documentElement.scrollHeight-height)
    } catch { notice(' · 没有存下，这次也没有取到') }
  }
  const request = async () => {
    try {
      const info = await bridge({type:'asset',part,href,inline})
      if (info.action === 'fill') {
        notice(' · 正在取图')
        lane = (lane+1)%lanes.length
        lanes[lane] = lanes[lane].then(fill)
        return
      }
      if (info.action === 'open') { placeholder.replaceWith(node); return }
      if (info.action === 'external') { placeholder.replaceWith(node); return }
      placeholder.replaceWith(show(info))
    } catch {
      placeholder.textContent = (node.alt || node.textContent || '附件') + ' · 未找到、无权限或超出限制'
    }
  }
  if (inline && /^(?:https?:)?\/\//i.test(href)) {
    if (/^https:\/\/pbs\.twimg\.com\//i.test(href)) return request()
    placeholder.textContent = (node.alt || '图片')+' · 未加载外部图片'
    // The label comes from the style sheet, because marks and translations count the characters of the text.
    const load = make('button', '', 'picture-load')
    load.type = 'button'
    load.setAttribute('aria-label','下载图片')
    load.onclick = async event => {
      event.preventDefault()
      load.disabled = true
      try { await bridge({type:'keepPicture',part,href}) }
      catch { load.disabled = false; load.dataset.failed = 'true' }
    }
    placeholder.append(load)
    return Promise.resolve()
  }
  return request()
}
function wireLink(a,part) {
  const href = a.getAttribute('href') || ''
  if (a.hasAttribute('data-footnote-ref')) a.dataset.noteTarget = 'p'+part+'-'+href.slice(1)
  a.removeAttribute('target')
  a.setAttribute('href','#')
  a.onclick = event => {
    event.preventDefault()
    if (href.startsWith('#')) {
      let key = href.slice(1)
      try { key = decodeURIComponent(key) } catch {}
      jump('p'+part+'-'+key)
    } else if (href) attachment(a,href,part,false)
  }
}
// A web address may hold `==` (every WeChat address does). Those signs are no highlight.
const addresses = /(?<=\]\()<?(?:[^\s()<>]|\([^\s()]*\))+|https?:\/\/(?:[^\s<>\[\]()"'`\u0080-\u{10FFFF}]|\([^\s()]*\))+/gu
function hideSigns(source) {
  return source.replace(addresses, (found, at) => {
    const closing = found.startsWith('http') && found.endsWith('==') && source.slice(at - 2, at) !== '](' ? 2 : 0
    return found.slice(0, found.length - closing).replaceAll('=', '\uE010') + found.slice(found.length - closing)
  })
}
const showSigns = text => text.replaceAll('\uE010', '=')
function renderPart(doc,part) {
  const root = make('article')
  root.id = 'part-'+part
  const tokens = []
  const prefix = 'SPK'+crypto.getRandomValues(new Uint32Array(1))[0]+'T'
  const token = (type,value) => prefix+(tokens.push({type,value:showSigns(value)})-1)+'Z'
  // 代码优先。公式和划线定界符先占位，避免被 GFM 当成删除线、链接或转义。
  const source = showSigns(hideSigns(doc.markdown).replace(/^(?: {0,3})(`{3,}|~{3,})[^\n]*\n[\s\S]*?^(?: {0,3})\1[ \t]*$|(`+)[^\n]*?\2|<!--[\s\S]*?-->|(\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([^\n]+?\\\)|(?<![\\$\d])\$(?!\s|\$)[^$\n]+?(?<!\s)\$(?![\d$]))|(!?\[\[[^\]\n]+\]\])|(?<!=)==([^= \t\n](?:(?:=?[^=\n])*=?[^= \t\n])?)==(?!=)/gm,
    (whole,fence,code,math,wiki,mark) => {
      if (fence || code) return whole
      if (math) return token('math',math)
      if (wiki) return token('wiki',wiki)
      if (mark) return token('mark',mark)
      return ''
    }))
  const template = document.createElement('template')
  template.innerHTML = window.markdown(source)
  root.append(template.content)
  const walker = document.createTreeWalker(root,NodeFilter.SHOW_TEXT)
  const texts = []
  while (walker.nextNode()) if (walker.currentNode.data.includes(prefix)) texts.push(walker.currentNode)
  for (const text of texts) {
    const frag = document.createDocumentFragment()
    let last = 0
    for (const m of text.data.matchAll(new RegExp(prefix+'(\\d+)Z','g'))) {
      const entry = tokens[Number(m[1])]
      if (!entry) continue
      frag.append(text.data.slice(last,m.index))
      last = m.index+m[0].length
      const {type,value} = entry
      if(type==='math') {
        const display = value.startsWith('$$') || value.startsWith('\\[')
        const n = value.startsWith('$') && !display ? 1 : 2
        const el = make('span',value)
        try {
          katex.render(value.slice(n,-n),el,{displayMode:display,trust:false,throwOnError:true,maxSize:20,maxExpand:600,output:'htmlAndMathml'})
        } catch { el.textContent=value }
        frag.append(el)
      } else if(type==='wiki') {
        const image = value.startsWith('!')
        const [href,alt] = value.slice(image?3:2,-2).split('|')
        const el = make(image?'img':'a', image?null:alt||href)
        el.setAttribute(image?'src':'href',href)
        if (image) el.alt = alt || href
        frag.append(el)
      } else {
        const mark = make('mark')
        mark.dataset.quote = value
        const inline = document.createElement('template')
        inline.innerHTML = window.markdown(value)
        const p = inline.content.firstElementChild
        if(p?.tagName==='P' && inline.content.childElementCount===1) mark.append(...p.childNodes)
        else mark.textContent = value
        frag.append(mark)
      }
    }
    frag.append(text.data.slice(last))
    text.replaceWith(frag)
  }
  for (const el of root.querySelectorAll('[id]')) el.id = 'p'+part+'-'+el.id
  for (const el of root.querySelectorAll('h1,h2,h3,h4,h5,h6')) {
    if(!el.id) el.id = 'p'+part+'-'+el.textContent.trim().toLowerCase().replace(/\s+/g,'-')
  }
  root.querySelectorAll('[data-footnotes] h2').forEach(h=>h.textContent='批注与脚注')
  for(const a of root.querySelectorAll('a')) wireLink(a,part)
  const loads = []
  for (const img of root.querySelectorAll('img')) {
    const src = img.getAttribute('src') || ''
    img.removeAttribute('src')
    if (/\.(?:pdf|mov|mp4|m4v|mp3|m4a|wav|aac|flac|ogg|webm)(?:$|[?#])/i.test(src)) {
      const a = make('a',img.alt || (/\.pdf/i.test(src)?'查看 PDF 原件':'播放本机媒体'),'attachment')
      a.setAttribute('href',src)
      wireLink(a,part)
      img.replaceWith(a)
    } else loads.push(attachment(img,src,part,true))
  }
  if(doc.video && !doc.markdown.includes(']('+doc.video+')')) {
    const video=make('a','播放本机视频','attachment')
    video.setAttribute('href',doc.video)
    wireLink(video,part)
    root.prepend(video)
  }
  if(doc.label) root.prepend(make('h2',doc.label,'part'))
  if(doc.pdf) {
    const link = make('a','查看 PDF 原件','attachment')
    link.setAttribute('href',doc.pdf)
    wireLink(link,part)
    root.prepend(link)
  }
  document.querySelector('main').append(root)
  root.normalize()
  for(const mark of root.querySelectorAll('mark')) {
    const comments = []
    for(let ref=mark.nextSibling;ref?.nodeName==='SUP';ref=ref.nextSibling) {
      const id = ref.querySelector('a')?.dataset.noteTarget
      const footnote = id && document.getElementById(id)
      if (footnote) comments.push(footnote.textContent.replace(/↩/g,'').trim())
    }
    mark.id = 'note-'+notes.length
    notes.push({id:mark.id,label:comments.length?'批注':'划线',quote:mark.textContent,comment:comments.join('\n')})
    mark.onclick = () => column?.showNote(mark.id)
  }
  const reflection = [...root.querySelectorAll('h2')].findLast(el=>el.textContent.trim()==='读后感')
  if(reflection) {
    reflection.id = 'reflection-'+part
    const lines = []
    for(let el=reflection.nextElementSibling;el && !el.matches('h1,h2,.footnotes');el=el.nextElementSibling) lines.push(el.textContent)
    notes.push({id:reflection.id,label:'读后感',quote:lines.join('\n'),comment:''})
  }
  return {root,loads}
}
function blocks(root) {
  return [...root.querySelectorAll(':scope > :not(ul,ol,.part,.attachment),li:not(.footnotes li)')]
}
// Keep the original DOM order and block indices for saved marks and Spark 1.0 positions.
const counterparts = new WeakMap()
function technicalLabel(str) {
  return str.trim().replace(/^the\s+/i,'').replace(/,\s*~\s*/g,',').replace(/\s/g,'')
}
function translations(root,speech=false) {
  const children = [...root.children]
  const heading = speech ? /^(演讲稿|整理稿|正文)$/ : /^(原文|正文)$/
  const start = children.findIndex(e=>e.matches('h2') && heading.test(e.textContent.trim()))
  const pairs = []
  let total = 0
  for (let i=start+1;i<children.length;i++) {
    const a=children[i], b=children[i+1]
    if (a.matches('h2') && (children[start]?.textContent.trim()==='原文' ||
        /^(读后感|参考文献|注释|相关链接)$/.test(a.textContent.trim()))) break
    if (!a.matches('p,ol,ul,blockquote,h1,h2,h3,h4,h5,h6') || a.matches('.part,.footnotes')) continue
    const text=speech ? a.textContent.trim().replace(/^[^:：\n]{1,50}[:：]\s*(?=\S)/, '') : a.textContent.trim()
    if (!text || text==='阅读原文') continue
    const han=(text.match(/\p{Script=Han}/gu)||[]).length
    if (!/[a-zA-Z]/.test(text) || han*5>text.length) continue
    if (a.matches('p,ol,ul')) total++
    if (!b?.matches('blockquote')) continue
    // Some translated technical texts repeat formulas verbatim. Pair those only in a bilingual document.
    if (!/\p{Script=Han}/u.test(b.textContent) &&
        technicalLabel(text)!==technicalLabel(b.textContent)) continue
    pairs.push([a,b])
    i++
  }
  if (!pairs.some(([,b])=>/\p{Script=Han}/u.test(b.textContent)) || (!speech && (pairs.length===1 ? (start<0 && !root.lang || total!==1) : pairs.length<total*.3))) return []
  for (const [a,b] of pairs) {
    a.lang=root.lang || 'en'; b.lang='zh'
    a.classList.add('original-en'); b.classList.add('translated-zh')
    counterparts.set(a,b); counterparts.set(b,a)
  }
  return pairs
}
// A pair occupies one position in the article, regardless of how many languages are visible.
let readingLength=0
const spans=new WeakMap()
function indexPositions() {
  if (!parts.some(p=>p.pairs.length)) return
  const ranges=new WeakMap()
  for(const p of parts) {
    p.start=readingLength
    for(const [original] of p.pairs) {
      if(!original.matches('ol,ul')) continue
      const entries=[...original.querySelectorAll('li')]
      entries.forEach((li,i)=>spans.set(li,{index:i,count:entries.length}))
    }
    p.positions=p.blocks.map(el=>{
      const segment=el.closest('.original-en,.translated-zh') || el
      const key=segment.matches('.translated-zh') ? counterparts.get(segment) : segment
      if (!ranges.has(key)) {
        const length=Math.max(24,key.textContent.trim().length)
        ranges.set(key,{start:readingLength,length})
        readingLength+=length
      }
      return ranges.get(key)
    })
  }
}
let languageAnchor
function displayPairs(pairs,mode) {
  for (const [a,b] of pairs) {
    a.classList.toggle('translation-hidden',mode==='zh')
    b.classList.toggle('translation-hidden',mode==='en')
  }
}
function setLanguage(mode) {
  if (!['en','zh','both'].includes(mode)) return
  // A translation and its original have different block IDs. Preserve the initiating
  // side when switching back to both, until the reader actually changes position.
  const pos=ready && scrollY>0 ? (languageAnchor?.y===scrollY ? languageAnchor.position : spot()) : null
  if (ready && !tools.querySelector('textarea')) {
    closeTools()
    getSelection().removeAllRanges()
  }
  document.documentElement.dataset.language=mode
  for (const p of parts) {
    displayPairs(p.pairs || [],mode)
    p.visible=p.blocks.map((node,index)=>({node,index})).filter(x=>!x.node.closest('.translation-hidden,.folded'))
  }
  episode?.visibility()
  if (!episode) column?.refresh()
  if (pos) restore(pos)
  languageAnchor=pos ? {position:pos,y:scrollY} : null
}
function spot() {
  const inset=episode?.height() || 0
  const activePart=parts.findLastIndex(s=>!s.root.hidden && s.root.getBoundingClientRect().top<=inset+5)
  const part=activePart>=0 ? activePart : Math.max(0,parts.findIndex(s=>!s.root.hidden))
  const list=parts[part].visible
  let low=0, high=list.length
  while(low<high) {
    const middle=(low+high)>>1
    if(list[middle].node.getBoundingClientRect().top<=inset+5) low=middle+1
    else high=middle
  }
  const block = list[low-1]?.index ?? -1, rect=list[low-1]?.node.getBoundingClientRect()
  // Notes and recommendations below the article are not part of what has been read.
  const tail=document.querySelector('main > :is(#reader-notes,#reader-related):not([hidden])')
  const full=document.documentElement.scrollHeight-innerHeight
  const extent=tail ? Math.min(full,Math.ceil(scrollY+tail.getBoundingClientRect().top-innerHeight)) : full
  let percent=extent>0 ? Math.min(100,Math.max(0,Math.round(scrollY*100/extent))) : tail && scrollY>0 ? 100 : 0
  const offset=rect ? Math.min(1,Math.max(0,(inset-rect.top)/Math.max(rect.height,1))):0
  if (readingLength && extent>0) {
    const range=parts[part].positions[block]
    const span=spans.get(parts[part].blocks[block])
    const fraction=span ? (span.index+offset)/span.count : offset
    const units=range ? range.start + range.length*fraction : parts[part].start
    percent=scrollY>=extent-1 ? 100 : Math.min(99,Math.round(units*100/readingLength))
  }
  if (episode && percent===100 && parts.some(p=>p.root.hidden || [...p.root.children].some(el=>el.hidden))) {
    // The end of a short summary does not complete the whole episode.
    const end=parts[part].positions?.[list.at(-1)?.index]
    if (end && readingLength) percent=Math.min(100,Math.round(100*(end.start+end.length)/readingLength))
    if (parts.at(-1).blocks.at(-1)?.closest('[hidden]')) percent=Math.min(99,percent)
  }
  return {type:'position',part,block,percent,offset,edition:episode?.current || null}
}
function restore(pos, withinEdition=false) {
  if(!pos || !parts[pos.part]) return
  // Personal devices share a fraction of the text, not a Mac DOM block.
  if(Number.isFinite(pos.remoteFraction)) {
    const target=readingLength*pos.remoteFraction
    if(target<=0) { scrollTo(0,0); return }
    for(const [part,p] of parts.entries()) {
      const block=p.positions.findIndex(r=>r && r.length>0 && r.start+r.length>=target)
      if(block<0) continue
      const r=p.positions[block]
      return restore({part,block,offset:Math.max(0,(target-r.start)/r.length)},withinEdition)
    }
    scrollTo(0,(document.documentElement.scrollHeight-innerHeight)*pos.remoteFraction)
    return
  }
  if(pos.block<0) { if(episode) scrollTo(0,0); else if(pos.part>0) parts[pos.part].root.scrollIntoView(); return }
  let nodes = parts[pos.part].blocks
  if(pos.imported) {
    // 与旧手机 Markdown.stripPreamble 同步。手机的块号不包括文件头、来源和日期。
    nodes = nodes.filter(e=>!e.classList.contains('footnotes'))
    if(nodes[0]?.matches('h1')) nodes.shift()
    while(nodes[0]?.matches('ul>li') && /^[^：:]{1,12}[：:]/.test(nodes[0].textContent.trim())) nodes.shift()
    if(nodes[0]?.matches('h1,h2,h3,h4,h5,h6') &&
       ['演讲稿','文字记录','整理稿','正文','内容总结','大会总结','节目总结'].includes(nodes[0].textContent.trim())) nodes.shift()
    if (parts[pos.part].clipTitle) {
      const normalized=s=>s.replace(/[\s*_“”"'‘’]/gu,'').toLowerCase()
      const title=normalized(parts[pos.part].clipTitle)
      const repeated=nodes.findIndex(e=>e.matches('h2') && normalized(e.textContent)===title)
      if (repeated>=0) nodes.splice(repeated,nodes[repeated+1]?.matches('blockquote:has(> :is(h1,h2,h3,h4,h5,h6))') ? 2 : 1)
    }
    if(pos.tab==='paperBody') {
      const body=nodes.findIndex(e=>e.matches('h2') && e.textContent.trim()==='正文')
      if(body>=0) nodes=nodes.slice(body+1)
    }
  }
  const block = nodes[pos.block]
  if(!block) return
  if (!withinEdition) episode?.reveal(block)
  const paired=counterparts.get(block.closest('.translation-hidden'))
  let visible=paired || block, fraction=pos.offset || 0
  const span=spans.get(block)
  if(paired && span) fraction=(span.index+fraction)/span.count
  if(paired?.matches('ol,ul')) {
    const items=paired.querySelectorAll('li')
    if(items.length) {
      const position=fraction*items.length, index=Math.min(items.length-1,Math.floor(position))
      visible=items[index]
      fraction=position-index
    }
  }
  const rect = visible.getBoundingClientRect()
  scrollTo(0,scrollY+rect.top+rect.height*fraction-(episode?.height() || 0))
}
// 「来源」 and the two dates that open an article become the one line under its title.
// The list is only hidden: marks and saved places count its characters.
function foldMetadata(root, model, header) {
  const list = [...root.children].slice(0,4).find(el => el.matches('ul'))
  if (!list) return
  const found = {}, hidden = []
  for (const item of list.children) {
    if (item.querySelector('a,mark,img,ul,ol')) continue
    const match = item.textContent.trim().match(/^(来源|发布时间|发表时间|收录时间)[：:]\s*(.+)$/u)
    if (!match) continue
    const key = match[1] === '来源' ? 'source' : match[1] === '收录时间' ? 'collected' : 'published'
    let value = match[2].trim()
    if (key !== 'source') {
      const date = value.match(/^(\d{4})(?:年|-|\/)(\d{1,2})(?:月|-|\/)(\d{1,2})/u)
      if (!date) continue
      const year = Number(date[1]) === new Date().getFullYear() ? '' : date[1]+' 年 '
      value = year+Number(date[2])+' 月 '+Number(date[3])+' 日'+(key === 'collected' ? '收录' : '发布')
    }
    found[key] = value
    hidden.push(item)
  }
  if (!found.published && !found.collected) return
  hidden.forEach(item => item.classList.add('folded'))
  if (hidden.length === list.children.length) list.classList.add('folded')
  // A hidden line has no place on the page, so it cannot be where the reader stands.
  parts[0].visible = parts[0].visible.filter(x => !x.node.closest('.folded'))
  const source = header.querySelector(':scope > .source')
  source.classList.add('folded')
  header.querySelector(':scope > div.meta').textContent =
    [found.source || source.textContent.split('　/　')[0], found.published, found.collected].filter(Boolean).join('，')
}
async function showArticle(model) {
  appearance(model.style)
  const header=document.querySelector('header')
  header.append(make('div',model.source,'source'),make('h1',model.title),make('div',model.info,'meta'))
  if(model.tags) header.append(make('div',model.tags,'tags'))
  if(model.remark) header.append(make('p','备注　'+model.remark,'meta'))
  const nav=make('nav')
  header.append(nav)
  for(const [i,doc] of model.docs.entries()) {
    if(doc.label) {
      const button=make('button',doc.label)
      button.onclick=()=>document.getElementById('part-'+i).scrollIntoView()
      nav.append(button)
    }
    parts.push(renderPart(doc,i))
  }
  if(!parts.length) document.querySelector('main').append(make('p','空白笔记'))
  await Promise.allSettled(parts.flatMap(p=>p.loads))
  await Promise.allSettled([...document.images].map(img=>img.decode()))
  await document.fonts.ready
  for(const [index,p] of parts.entries()) {
    p.blocks=blocks(p.root)
    if (model.kind==='剪藏' || model.kind==='信息') p.clipTitle=model.title
    const episode = model.kind==='播客' && [...p.root.children].some(e=>e.matches('h2') && e.textContent.trim()==='整理稿')
    if (model.originalLanguage) p.root.lang=model.originalLanguage
    p.pairs=translations(p.root,episode || model.docs[index].path?.split('/').includes('speech'))
  }
  indexPositions()
  const available=parts.some(p=>p.pairs.length>0)
  const preference=await bridge({type:'bilingual',available})
  setLanguage(available ? preference : 'both')
  model.personal.forEach((entries,i)=>entries.forEach(mark=>applyMark(mark,i)))
  if(model.kind==='播客') {
    styleEpisode(model)
  }
  episode=makeEpisode(model,nav)
  if(!episode && parts.length && model.kind!=='播客' && model.kind!=='简报') foldMetadata(parts[0].root,model,header)
  column=episode ? episode.rail : model.column ? readerColumn(model) : null
  await bridge({type:'notes',notes})
  if (model.citation) {
    const {part,target,quote,index,total} = model.citation
    if (target==='evidence') {
      const normalize=s=>s.replace(/!\[(.*?)\]\(.*?\)/g,'').replace(/\[(.*?)\]\(.*?\)/g,'$1').replace(/[^\p{L}\p{N}]/gu,'').toLowerCase()
      const needle=normalize(quote)
      const matches=(parts[part]?.blocks || []).filter(node=>needle && normalize(node.textContent)===needle)
      if(matches.length===1) {
        const node=matches[0]
        if(!node.id)node.id='spark-evidence-'+part
        jump(node.id)
      } else header.append(make('div','未能唯一定位引用，请核对原文。','message'))
    } else {
    const hits = [...(parts[part]?.root.querySelectorAll('mark') || [])].filter(e=>e.dataset.quote===quote)
    const id = target === 'reflection' ? 'reflection-'+part : target || (hits.length===total && hits[index]?.id)
    if (id && document.getElementById(id)) jump(id)
    else header.append(make('div','原文位置已变化，请核对笔记。','message'))
    }
  } else if(!scrollY) restore(model.saved)
  // The programmatic restore may deliver its scroll event after installation.
  let restoredY=Number.isFinite(model.saved?.remoteFraction) && !model.citation ? scrollY : null
  let lastSent=0, pending=0
  const send=()=>{pending=0;lastSent=Date.now();bridge(spot())}
  window.addEventListener('scroll',()=>{
    if (!ready || scrollY===restoredY) return
    restoredY=null
    clearTimeout(pending)
    if (Date.now()-lastSent>300) send()
    else pending=setTimeout(send,120)
  },{passive:true})
  window.addEventListener('scrollend',()=>{
    if (!ready || !pending) return
    clearTimeout(pending)
    pending=0
    send()
  },{passive:true})
  ready=true
  episode?.progress()
  if (!model.saved || (episode && model.citation && active?.getClientRects().length)) await bridge(spot())
  return notes.length
}
