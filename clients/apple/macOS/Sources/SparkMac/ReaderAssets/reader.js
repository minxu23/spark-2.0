'use strict'
const bridge = payload => window.webkit.messageHandlers.spark.postMessage(payload)
const make = (tag, text, cls) => {
  const el = document.createElement(tag)
  if (text != null) el.textContent = text
  if (cls) el.className = cls
  return el
}
const notes = [], parts = []
let active, ready = false
function jump(id) {
  const target = document.getElementById(id)
  if (!target) return
  target.scrollIntoView({block:'center'})
  active?.classList.remove('focused')
  target.classList.add('focused')
  active = target
  setTimeout(()=>target.classList.remove('focused'),1600)
}
function appearance(style) {
  for (const [key,value] of Object.entries(style)) document.documentElement.style.setProperty('--'+key,value)
}
function attachment(node, href, part, inline) {
  const placeholder = make('span', node.alt || node.textContent || '附件', 'message')
  node.replaceWith(placeholder)
  const request = async () => {
    try {
      const info = await bridge({type:'asset',part,href,inline})
      if (info.action === 'open') { placeholder.replaceWith(node); return }
      if (info.action === 'external') { placeholder.replaceWith(node); return }
      if (!info.bytes) throw Error()
      const bytes = Uint8Array.from(atob(info.bytes), c=>c.charCodeAt(0))
      const resource = URL.createObjectURL(new Blob([bytes],{type:info.mime}))
      const kind = info.mime.split('/')[0]
      const media = make(kind === 'image' ? 'img' : kind)
      media.alt = node.alt || node.textContent || ''
      media.controls = true
      media.onerror = () => media.replaceWith(make('span','附件格式暂不支持 · '+media.alt,'message'))
      media.src = resource
      placeholder.replaceWith(media)
    } catch {
      placeholder.textContent = (node.alt || node.textContent || '附件') + ' · 未找到、无权限或超出限制'
    }
  }
  if (inline && /^(?:https?:)?\/\//i.test(href)) {
    placeholder.textContent = (node.alt || '图片')+' · 未加载外部图片'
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
function renderPart(doc,part) {
  const root = make('article')
  root.id = 'part-'+part
  const tokens = []
  const prefix = 'SPK'+crypto.getRandomValues(new Uint32Array(1))[0]+'T'
  const token = (type,value) => prefix+(tokens.push({type,value})-1)+'Z'
  // 代码优先。公式和划线定界符先占位，避免被 GFM 当成删除线、链接或转义。
  const source = doc.markdown.replace(/^(?: {0,3})(`{3,}|~{3,})[^\n]*\n[\s\S]*?^(?: {0,3})\1[ \t]*$|(`+)[^\n]*?\2|<!--[\s\S]*?-->|(\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([^\n]+?\\\)|(?<![\\$\d])\$(?!\s|\$)[^$\n]+?(?<!\s)\$(?![\d$]))|(!?\[\[[^\]\n]+\]\])|(?<!=)==([^=\n](?:=?[^=\n])*)==(?!=)/gm,
    (whole,fence,code,math,wiki,mark) => {
      if (fence || code) return whole
      if (math) return token('math',math)
      if (wiki) return token('wiki',wiki)
      if (mark) return token('mark',mark)
      return ''
    })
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
    mark.onclick = () => bridge({type:'note',id:mark.id})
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
function spot() {
  const part = Math.max(0,parts.findLastIndex(s=>s.root.getBoundingClientRect().top<=5))
  const list=parts[part].blocks
  let low=0, high=list.length
  while(low<high) {
    const middle=(low+high)>>1
    if(list[middle].getBoundingClientRect().top<=5) low=middle+1
    else high=middle
  }
  const block = low-1, rect=list[block]?.getBoundingClientRect()
  const extent = document.documentElement.scrollHeight-innerHeight
  const percent=extent>0 ? Math.min(100,Math.max(0,Math.round(scrollY*100/extent))) : 0
  return {type:'position',part,block,percent,offset:rect ? Math.max(0,-rect.top/Math.max(rect.height,1)):0}
}
function restore(pos) {
  if(!pos || !parts[pos.part]) return
  if(pos.block<0) { if(pos.part>0) parts[pos.part].root.scrollIntoView(); return }
  let nodes = parts[pos.part].blocks
  if(pos.imported) {
    // 与旧手机 Markdown.stripPreamble 同步。手机的块号不包括文件头、来源和日期。
    nodes = nodes.filter(e=>!e.classList.contains('footnotes'))
    if(nodes[0]?.matches('h1')) nodes.shift()
    while(nodes[0]?.matches('ul>li') && /^[^：:]{1,12}[：:]/.test(nodes[0].textContent.trim())) nodes.shift()
    if(nodes[0]?.matches('h1,h2,h3,h4,h5,h6') &&
       ['演讲稿','文字记录','整理稿','正文','内容总结','大会总结','节目总结'].includes(nodes[0].textContent.trim())) nodes.shift()
    if(pos.tab==='paperBody') {
      const body=nodes.findIndex(e=>e.matches('h2') && e.textContent.trim()==='正文')
      if(body>=0) nodes=nodes.slice(body+1)
    }
  }
  const block = nodes[pos.block]
  if(!block) return
  const rect = block.getBoundingClientRect()
  scrollTo(0,scrollY+rect.top+rect.height*pos.offset)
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
  for(const p of parts) p.blocks=blocks(p.root)
  model.personal.forEach((entries,i)=>entries.forEach(mark=>applyMark(mark,i)))
  await bridge({type:'notes',notes})
  if (model.citation) {
    const {part,target,quote,index,total} = model.citation
    const hits = [...(parts[part]?.root.querySelectorAll('mark') || [])].filter(e=>e.dataset.quote===quote)
    const id = target === 'reflection' ? 'reflection-'+part : target || (hits.length===total && hits[index]?.id)
    if (id && document.getElementById(id)) jump(id)
    else header.append(make('div','原文位置已变化，请核对笔记。','message'))
  } else if(!scrollY) restore(model.saved)
  let lastSent=0, pending=0
  const send=()=>{lastSent=Date.now();bridge(spot())}
  window.addEventListener('scroll',()=>{
    if (!ready) return
    clearTimeout(pending)
    if (Date.now()-lastSent>300) send()
    else pending=setTimeout(send,120)
  },{passive:true})
  ready=true
  if (!model.saved) await bridge(spot())
  return notes.length
}
