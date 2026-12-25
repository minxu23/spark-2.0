// Keep the original document tree, part numbers and mark offsets intact.
let episode = null
function makeEpisode(model, oldNav) {
  if (model.kind !== '播客') return null
  const titles = {note:'小结',speech:'整理稿',speech_en:'英文稿'}
  const roles = new Map(), sections = new Map()
  const all = []
  for (const [i,doc] of model.docs.entries()) {
    const children = [...parts[i].root.children]
    const direct = ({note:'note',speech:'speech',speech_en:'speech_en',transcript:'transcript',article:'transcript'})[doc.tab]
      || ({小结:'note',整理稿:'speech',英文整理稿:'speech_en',文字记录:'transcript',原文:'transcript'})[doc.label]
    const boundaries = new Map()
    if (!direct || model.docs.length===1) {
      for (const child of children) {
        if (!child.matches('h2:not(.part)')) continue
        const text = child.textContent.trim()
        if (/^(单集小结|小结|节目总结|内容摘要)([（(].*)?$/.test(text)) boundaries.set(child,'note')
        else if (/^(整理稿|演讲稿)$/.test(text)) boundaries.set(child,'speech')
        else if (/^(原文|英文原文|文字记录|完整文字记录|全文实录)$/.test(text)) boundaries.set(child,'transcript')
      }
    }
    let inManuscript=false
    for (const [heading,kind] of boundaries) {
      if (kind==='speech') inManuscript=true
      if (inManuscript && heading.textContent.trim()==='小结') boundaries.delete(heading)
    }
    // A concluding 小结 inside a standalone manuscript is a chapter.
    if (direct && doc.tab!=='article' && new Set(boundaries.values()).size < 2) boundaries.clear()
    let role = boundaries.values().next().value || direct || 'transcript'
    roles.set(parts[i].root,role)
    for (const child of children) {
      role = boundaries.get(child) || role
      if(boundaries.has(child) && /^(小结|单集小结|整理稿|演讲稿|文字记录)$/.test(child.textContent.trim()))
        child.classList.add('episode-type-redundant')
      roles.set(child,role)
      all.push(child)
      if (!sections.has(role)) sections.set(role,[])
      sections.get(role).push(child)
    }
  }
  const raw=typeof model.rawTranscript==='string' ? model.rawTranscript.trim() : ''
  if (!sections.size) return null
  const isChapter=el=>el.matches('h2,h3,h4') && !el.matches('.part,.episode-type-redundant') && el.textContent.trim()
  const visibleChapter=el=>isChapter(el) && !el.matches('.translation-hidden')
  if (sections.size===1 && !raw) {
    const nodes=sections.values().next().value
    // Both languages can become visible after initialization.
    if(nodes.filter(isChapter).length<2 && episodeSegmentAnchors(nodes, true).length<2) {
      oldNav.remove()
      return null
    }
  }
  oldNav.remove()
  const bar=make('div'), row=make('div'), group=make('div'), meta=make('div')
  bar.id='episode-nav'
  row.className='episode-row'
  group.className='episode-group'
  group.setAttribute('role','group')
  group.setAttribute('aria-label','切换播客文稿')
  meta.className='episode-meta'
  const indicator=make('span',null,'episode-meter')
  const chapter=make('select')
  chapter.setAttribute('aria-label','跳到章节')
  const chapterLabel=make('label','目录')
  chapterLabel.append(chapter)
  const top=make('button','↑')
  top.setAttribute('aria-label','返回本稿开头')
  top.title='返回本稿开头'
  top.onclick=()=>scrollTo(0,0)
  meta.append(chapterLabel,top)
  row.append(group,meta)
  bar.append(row,indicator)
  document.body.prepend(bar)
  const buttons=new Map(), saved=new Map()
  let current, headings=[], lastHeading=-1
  const owner = node=>node?.closest('article > *')
  const roleOf = node=>roles.get(owner(node) || node)
  const height=()=>bar.offsetHeight
  const keys=Object.keys(titles).filter(k=>sections.has(k))
  const oldDoc=!raw && model.docs.find(doc=>doc.tab==='transcript')
  const captions=oldDoc ? legacyCaptions(oldDoc.markdown) : ''
  const timed=captions ? subtitleIndex(captions) : null
  const anchors=legacyAnchors(timed,(sections.get('speech')||[]).filter(n=>n.matches('p.original-en')))
  const verify=raw || timed ? transcriptViewer(raw || captions,meta,model,timed,anchors) : null
  for(const [source,cue] of anchors) {
    for(const node of [source,counterparts.get(source)]) {
      if(!node) continue
      const button=make('button',null,'quote-link')
      button.dataset.legacy=cue.time
      button.setAttribute('aria-label','查看原话 '+cue.time)
      button.setAttribute('aria-haspopup','dialog')
      button.onclick=()=>verify(node,button)
      node.append(button)
    }
  }
  if(raw && verify) for(const line of sections.get('speech') || []) {
    if(!line.matches('p:has(> strong:only-child)') || !/\d+:\d{2}$/.test(line.textContent.trim())) continue
    const next=line.nextElementSibling
    if(!next?.matches('p,blockquote') || roles.get(next)!=='speech') continue
    const button=make('button',null,'quote-link')
    button.setAttribute('aria-label','查看原话')
    button.setAttribute('aria-haspopup','dialog')
    button.onclick=()=>verify(next.matches('.translation-hidden') ? counterparts.get(next) || next : next,button)
    line.append(button)
  }
  // Legacy Markdown keeps its real nodes for note jumps and saved offsets.
  let legacy, previousDraft=keys[0]
  if(keys.length && sections.has('transcript')) {
    legacy=make('button','旧稿原文')
    legacy.id='legacy-source'
    legacy.onclick=()=>select(current==='transcript' ? previousDraft : 'transcript')
    meta.prepend(legacy)
  }
  const rail=episodeRail(row,meta,model.episodeTopics)
  const first=anchors.entries().next().value
  if(first) {
    const [source,cue]=first
    const jump=make('button',cue.time+'　查看原话 ↗','quote-jump')
    jump.onclick=()=>{
      select('speech')
      const node=[source,counterparts.get(source)].find(el=>el?.getClientRects().length)
      if(!node) return
      node.scrollIntoView({block:'center',behavior:'instant'})
      verify(node,node.querySelector('.quote-link'))
    }
    meta.prepend(jump)
  }
  const timedChapters=(sections.get('note') || []).filter(el=>
    el.matches('h3,h4') && /^([0-9]+:)?[0-9]{1,2}:[0-5][0-9]\s/.test(el.textContent.trim()))
  const sectionChapters=model.docs.length===1 && sections.has('speech') && !timedChapters.length
    ? episodeSectionChapters(sections.get('note') || []) : []
  const shortTitle=episodeChapterLabels(model.chapterLabels,all.filter(isChapter))
  let draftDirectory=false, noteDirectory=false, sectionDirectory=false
  function jumpToChapter(el) {
    if(noteDirectory && current!=='note') select('note')
    else if(draftDirectory) select('speech')
    el.scrollIntoView({block:'start'})
    progress()
  }
  function refreshChapters() {
    headings=sections.get(current).filter(visibleChapter)
    const speech=(sections.get('speech') || []).filter(visibleChapter)
    sectionDirectory=(current==='note' || current==='speech') && speech.length<2 && sectionChapters.length>0
    if(sectionDirectory) headings=sectionChapters
    // Older transcripts often contain no chapters. Offer real paragraph anchors
    // and distinguish these from editorial chapter titles.
    const segments=!sectionDirectory && headings.length<2
    if(segments) headings=episodeSegmentAnchors(sections.get(current))
    chapterLabel.firstChild.textContent=segments?'段落':'目录'
    chapter.setAttribute('aria-label',segments?'跳到段落':'跳到章节')
    chapter.replaceChildren(new Option('回到开头','-1'))
    headings.forEach((el,i)=>{
      const {full,caption,time}=episodeDirectoryTitle(el,segments,shortTitle)
      const prefix=segments ? (i+1)+'  ·  ' : ''
      const option=new Option(prefix+(time ? time+' ' : '')+caption,String(i))
      option.title=full
      option.setAttribute('aria-label',prefix+full)
      chapter.add(option)
    })
    chapterLabel.hidden=!sectionDirectory && headings.length<2
    const visible=new Set(sections.get(current))
    noteDirectory=sectionDirectory || current!=='transcript' && speech.length<2 && timedChapters.length>=2
    // The original has no chapters of its own as a rule. It then keeps the directory of the manuscript.
    draftDirectory=(current==='note' || current==='transcript' && segments) && speech.length>=2
    const directory=noteDirectory && !sectionDirectory ? timedChapters : draftDirectory ? speech : headings
    const times=draftDirectory || current==='speech' && !segments && !sectionDirectory ? model.chapterTimes : null
    rail.update(directory,!noteDirectory && !draftDirectory && segments,parts.some(p=>p.pairs.some(([node])=>visible.has(node))),
      times?.length===directory.length ? times : null,jumpToChapter,shortTitle)
    lastHeading=-2
  }
  chapter.onchange=()=>{
    const el=headings[Number(chapter.value)]
    if(el && sectionDirectory) jumpToChapter(el)
    else if(el) el.scrollIntoView({block:'start'})
    else scrollTo(0,0)
  }
  function progress() {
    const extent=document.documentElement.scrollHeight-innerHeight
    const ratio=extent>0?Math.min(1,Math.max(0,scrollY/extent)):0
    indicator.style.transform='scaleX('+ratio+')'
    top.disabled=scrollY<1
    let low=0,high=sectionDirectory && current!=='note' ? 0 : headings.length
    while(low<high) {
      const mid=(low+high)>>1
      if(headings[mid].getBoundingClientRect().top<=height()+24) low=mid+1
      else high=mid
    }
    if (low-1!==lastHeading) {
      lastHeading=low-1
      if(noteDirectory && !sectionDirectory) rail.active(current==='note' ? timedChapters.indexOf(headings[lastHeading]) : 0)
      else if(!draftDirectory) rail.active(lastHeading)
      chapter.value=String(lastHeading)
      const option=chapter.selectedOptions[0]
      chapterLabel.title=option?.title || option?.text || '回到开头'
    }
  }
  function visibility() {
    for(const p of parts) {
      p.visible=p.blocks.map((node,index)=>({node,index})).filter(x=>!x.node.closest('.translation-hidden,[hidden]'))
    }
    refreshChapters()
    progress()
  }
  const chapterAt=()=>headings[lastHeading]?.textContent.trim()
  function layoutKey() {
    return [innerWidth,innerHeight,document.documentElement.scrollHeight,
            document.documentElement.dataset.language,document.documentElement.style.cssText].join('|')
  }
  function select(key, resume=true) {
    if (!sections.has(key) || current===key) return
    const from={text:current && chapterAt(),index:lastHeading,count:headings.length,key:current,chapters:headings.every(isChapter) && !sectionDirectory}
    if (current && ready) saved.set(current,{anchor:spot(),y:scrollY,layout:layoutKey()})
    if(legacy) {
      if(current && current!=='transcript') previousDraft=current
      legacy.textContent=key==='transcript' ? '返回'+titles[previousDraft] : '旧稿原文'
    }
    document.querySelector('#subtitle-viewer[open]')?.close()
    current=key
    languageAnchor=null
    if (ready && !tools.querySelector('textarea')) {closeTools();getSelection().removeAllRanges()}
    for(const [id,button] of buttons) button.setAttribute('aria-pressed',String(id===key))
    const nodes=new Set(sections.get(key))
    for(const node of all) node.hidden=!nodes.has(node)
    for(const p of parts) p.root.hidden=![...p.root.children].some(el=>!el.hidden)
    visibility()
    const available=parts.some(p=>p.pairs.some(([a])=>nodes.has(a)))
    bridge({type:'bilingual',available,inline:true})
    if (resume) {
      // Stay in the section that is being read. The English manuscript has the same chapters under other names.
      const chapters=sections.get(key).filter(visibleChapter)
      const translated=from.chapters && [from.key,key].every(k=>k?.startsWith('speech')) && chapters.length===from.count
      const section=ready && scrollY>40 && from.index>=0 &&
        (chapters.find(el=>el.textContent.trim()===from.text) || translated && chapters[from.index])
      scrollTo(0,0)
      const previous=saved.get(key)
      if(previous?.layout===layoutKey()) scrollTo(0,previous.y)
      else if(previous) restore(previous.anchor)
      progress()
      if(section && headings[lastHeading]!==section) section.scrollIntoView({block:'start'})
      progress()
      if(ready) bridge(spot())
    }
  }
  for(const key of sections.size>1 ? keys : []) {
    const button=make('button',titles[key])
    button.dataset.edition=key
    button.onclick=()=>select(key)
    button.onkeydown=e=>{
      if(!['ArrowLeft','ArrowRight','Home','End'].includes(e.key)) return
      e.preventDefault()
      const next=e.key==='Home'?0:e.key==='End'?keys.length-1:
        (keys.indexOf(key)+(e.key==='ArrowLeft'?-1:1)+keys.length)%keys.length
      buttons.get(keys[next]).focus({preventScroll:true})
      select(keys[next])
    }
    group.append(button)
    buttons.set(key,button)
  }
  document.documentElement.classList.add('has-editions')
  const initial=model.saved
  select(initial?.edition && sections.has(initial.edition) ? initial.edition :
    roleOf(parts[initial?.part]?.blocks[initial?.block]) || roleOf(parts[initial?.part]?.root.firstElementChild) || keys[0] || 'transcript',false)
  window.addEventListener('scroll',progress,{passive:true})
  window.addEventListener('resize',progress)
  return {height,visibility,progress,rail, get current(){return current},
    verify,
    reveal(node) {
      const role=roleOf(node)
      if (role && node.closest('[hidden]')) select(role,false)
    }}
}

function episodeSegmentAnchors(nodes, includeHidden=false) {
  const anchors=[]
  let count=0
  for(const node of nodes) {
    if(!node.matches('p,blockquote,ul,ol') || node.matches('.episode-type-metadata')) continue
    if(!includeHidden && node.matches('.translation-hidden')) continue
    const length=node.textContent.trim().length
    if(!length) continue
    if(count===0) anchors.push(node)
    count+=length
    if(count>=1600) count=0
  }
  return anchors
}

function episodeDirectoryTitle(node,segments,shortTitle) {
  const full=node.textContent.trim().replace(/\s+/g,' ')
  const stamp=full.match(/^(?:\[((?:\d+:)?\d{1,2}:[0-5]\d)\]|((?:\d+:)?\d{1,2}:[0-5]\d))\s+(?=\S)/)
  const text=stamp ? full.slice(stamp[0].length) : full
  const alias=segments ? undefined : shortTitle(node)
  // Drop explicit framing only. A colon, comma or sentence boundary alone can
  // separate a premise from its qualifier, a comparison or a second topic.
  const topic=text.match(/^(?:(?:本章|本节|本段)(?:主要)?(?:讨论|介绍|探讨)|(?:this chapter|this section) (?:covers|discusses))\s*[:：]\s*(.+)$/iu)?.[1]
  const caption=alias || (topic && Array.from(topic).length<=24 ? topic : text)
  return {full,caption,time:stamp?.[1] || stamp?.[2]}
}

function episodeSectionChapters(note) {
  let inSections=false
  const chapters=[]
  for(const node of note) {
    if(node.matches('h1,h2,h3')) inSections=node.matches('h3') && node.textContent.trim()==='分段'
    else if(inSections && node.matches('h4') && node.textContent.trim()) chapters.push(node)
  }
  return chapters
}

function episodeChapterTitle(node) {
  const title=node.textContent.trim().replace(/^\[(?:\d+:)?\d{1,2}:[0-5]\d\]\s+/, '')
  const link=node.firstElementChild
  const stamp=title.match(/^(?:\d+:)?\d{1,2}:[0-5]\d(?=\s)/)?.[0]
  return stamp && link?.matches('a') && link.textContent===stamp
    ? title.slice(stamp.length).trimStart() : title
}

function episodeChapterLabels(labels, headings) {
  const aliases=new Map(), counts=new Map()
  for(const entry of labels || []) {
    const title=entry?.title, short=entry?.short
    if(typeof title!=='string' || !title.trim()) continue
    aliases.set(title,!aliases.has(title) && typeof short==='string' && Array.from(short.trim()).length>=8 && Array.from(short.trim()).length<=14 && !/[\r\n]/.test(short)
      ? short.trim() : undefined)
  }
  const matches=new Map()
  if(!aliases.size) return node=>matches.get(node)
  for(const node of headings) {
    const title=episodeChapterTitle(node)
    if(!aliases.get(title)) continue
    counts.set(title,(counts.get(title) || 0)+1)
    matches.set(node,title)
  }
  return node=>{
    const title=matches.get(node)
    return counts.get(title)===1 ? aliases.get(title) : undefined
  }
}

// Raw attachments never enter the article DOM or its position/annotation index.
function subtitleIndex(raw) {
  const cues=[]
  const seconds=t=>t.replace(',','.').split(':').reduce((n,v)=>60*n+Number(v),0)
  const timedFile=raw.includes('-->')
  let joined='', last='', cue, metadata=false
  for(const line of raw.replace(/^\uFEFF/,'').split(/\r\n?|\n/)) {
    const s=line.trim()
    if(!s) { cue=null; metadata=false; continue }
    if(!cue && /^(NOTE(?: |$)|STYLE$|REGION$)/.test(s)) metadata=true
    if(metadata) continue
    const timing=s.match(/^((?:\d{2,}:)?[0-5]\d:[0-5]\d[.,]\d{3})\s+-->\s+((?:\d{2,}:)?[0-5]\d:[0-5]\d[.,]\d{3})(?:\s+.*)?$/)
    const stamp=!timedFile && s.match(/^\[((?:\d{1,}:)?[0-5]?\d:[0-5]\d(?:[.,]\d{1,3})?)\]\s*(.*)$/)
    if(!timing && s.includes('-->')) return null
    if(timing && !Number.isFinite(seconds(timing[2]))) return null
    if(timing || stamp) {
      if(timing && seconds(timing[2])<=seconds(timing[1])) return null
      const time=(timing||stamp)[1]
      const startTime=seconds(time)
      if(!Number.isFinite(startTime) || (cues.length && startTime<cues.at(-1).startTime)) return null
      cue={time,startTime,endTime:timing ? seconds(timing[2]) : startTime,text:stamp?.[2] || ''}
      cues.push(cue)
    } else if(cue) cue.text+=(cue.text?'\n':'')+s
    else if(!timedFile) return null
  }
  for(const item of cues) {
    // Preserve word boundaries across cues. Never render cue markup as HTML.
    const key=subtitleKey(item.text.replace(/<[^<>\n]+>/g,''))
    if(!key) continue
    if(last && !hanBoundary(last,key[0])) joined+=' '
    last=key.at(-1)
    item.start=joined.length
    joined+=key
    item.end=joined.length
  }
  return {joined,cues}
}
function hanBoundary(left,right) {
  return /\p{Script=Han}/u.test(left+right)
}
function subtitleKey(text) {
  return text.normalize('NFC').toLowerCase()
    .replace(/[，。！？、；：“”‘’「」!?;"']|[.,:](?!\d)/gu,' ')
    .trim().replace(/\s+/gu,' ').replace(/(?<=\p{Script=Han}) | (?=\p{Script=Han})/gu,'')
}
function correspondingCues(index,text) {
  if(!index) return []
  const key=subtitleKey(text)
  if((key.match(/[\p{L}\p{N}]/gu)||[]).length<12) return []
  const at=index.joined.indexOf(key)
  if(at<0 || index.joined.indexOf(key,at+1)>=0) return []
  const end=at+key.length
  // A paragraph ending in “1” must not match a cue ending in “10”.
  const splitWord=i=>i>0 && i<index.joined.length &&
    /^[\p{L}\p{N}]{2}$/u.test(index.joined.slice(i-1,i+1)) &&
    !hanBoundary(index.joined[i-1],index.joined[i])
  if(splitWord(at) || splitWord(end)) return []
  if(/\d[.,:]\d/.test(index.joined.slice(end-1,end+2)) ||
     /\d[.,:]\d/.test(index.joined.slice(at-2,at+1))) return []
  const hits=index.cues.filter(c=>c.end>at && c.start<end)
  // A Han substring can exclude a negation (不支持 → 支持). Require full cue edges.
  if(hits.length && /\p{Script=Han}/u.test(key) &&
     (hits[0].start !== at || hits.at(-1).end !== end)) return []
  if(hits.some((c,i)=>i && c.startTime-hits[i-1].endTime>8)) return []
  return hits
}

function transcriptViewer(raw,meta,model,timed,anchors) {
  const open=make('button','完整字幕')
  open.title='选择正文段落可查看原话'
  open.setAttribute('aria-haspopup','dialog')
  meta.prepend(open)
  const panel=make('dialog'), title=make('strong'), close=make('button','关闭')
  panel.id='subtitle-viewer'
  title.id='subtitle-title'
  panel.setAttribute('aria-labelledby',title.id)
  const head=make('div'), content=make('div'), full=make('button','查看完整字幕')
  content.tabIndex=0
  content.setAttribute('role','region')
  content.setAttribute('aria-labelledby',title.id)
  head.append(title,full,close)
  panel.append(head,content)
  document.body.append(panel)
  let index=timed || undefined, origin, passage
  function show(node,trigger) {
    if(!panel.open || node) origin=trigger || node || open
    if(node && index===undefined) index=subtitleIndex(raw)
    const pair=node?.closest('.translated-zh')
    const source=pair ? counterparts.get(pair) : node
    const fragment=anchors.get(source)
    const hits=fragment ? [fragment] : node ? correspondingCues(index,source?.textContent || '') : []
    const wide=document.documentElement.classList.contains('episode-wide')
    passage?.classList.remove('quote-passage')
    passage=hits.length ? node : null
    passage?.classList.add('quote-passage')
    title.textContent=hits.length?'查看原话':'完整字幕'
    full.hidden=!hits.length
    panel.querySelector('.quote-origin')?.remove()
    if(fragment) head.after(make('div','按英文片段定位 · 原始字幕','quote-origin'))
    content.replaceChildren()
    if(hits.length) {
      const start=index.cues.indexOf(hits[0]), end=start+hits.length
      const context=wide || fragment ? index.cues.slice(Math.max(0,start-1),end+2) : hits
      for(const cue of context) {
        const line=make('div',null,hits.includes(cue)?'cue current':'cue')
        const stamp=make('time',cue.time.replace(/[.,]000$/,''))
        stamp.dateTime='PT'+cue.startTime+'S'
        line.append(stamp,make('div',cue.text))
        content.append(line)
      }
    } else {
      if(node) content.append(make('div','无法可靠定位所选段落，以下为完整字幕。','message'))
      content.append(make('div',raw))
    }
    if(!panel.open) {
      if(wide) panel.show()
      else panel.showModal()
    }
    let player=panel.querySelector('.episode-player')
    if(!hits.length) player?.dispose()
    else {
      if(!player) {
        player=mountEpisodePlayer(model,panel)
        panel.insertBefore(player,content)
      }
      player.cueStart=hits[0].startTime
      player.refresh()
    }
    content.scrollTop=0
    const matched=content.querySelector('.current')
    if(matched) content.scrollTop=Math.max(0,matched.getBoundingClientRect().top-content.getBoundingClientRect().top-content.clientHeight*.3)
    content.focus({preventScroll:true})
  }
  panel.addEventListener('keydown',event=>{
    if(event.key==='Escape') {
      event.preventDefault()
      event.stopPropagation()
      panel.close()
    }
  })
  new MutationObserver(()=>{
    if(panel.open && panel.matches(':modal')===document.documentElement.classList.contains('episode-wide')) panel.close()
  }).observe(document.documentElement,{attributeFilter:['class']})
  open.onclick=full.onclick=()=>show()
  close.onclick=()=>panel.close()
  panel.onclose=()=>{
    if(!panel.open) {
      passage?.classList.remove('quote-passage')
      panel.querySelector('.episode-player')?.dispose()
    }
    if(document.activeElement?.closest('#episode-info')) return
    if(panel.open || !origin || origin.closest('[hidden],.translation-hidden')) return
    const temporary=!origin.hasAttribute('tabindex') && origin!==open
    if(temporary) origin.tabIndex=-1
    origin.focus({preventScroll:true})
    if(temporary) origin.addEventListener('blur',()=>origin.removeAttribute('tabindex'),{once:true})
  }
  return (node,trigger)=>{ closeTools(); show(node,trigger) }
}


// Spark 1 stores the original captions as linked timestamps in a separate
// Markdown document. Read only that document; never fetch its links.
function legacyCaptions(markdown) {
  const records=[]
  const lines=markdown.replace(/\r/g,'').split('\n')
  for(let i=0;i<lines.length;i++) {
    const m=lines[i].match(/^\*\*\[((?:\d+:)?\d{1,2}:[0-5]\d)\]\(https?:\/\/[^\s]+\)\*\*\s*(.*)$/)
    if(!m) continue
    const text=[m[2]]
    while(i+1<lines.length && lines[i+1].trim() && !/^(?:#|\*\*\[)/.test(lines[i+1])) text.push(lines[++i])
    const body=text.join(' ').trim()
    if(body) records.push('['+m[1].padStart(5,'0')+'] '+body)
  }
  return records.join('\n')
}

// A legacy edited paragraph may span several cues. Require a unique verbatim
// run starting at a cue boundary. The UI labels it as a fragment, not an
// exact match for the entire translated paragraph.
function legacyAnchors(index,paragraphs) {
  const result=new Map()
  if(!index) return result
  const width=12, byStart=new Map(), occurrences=new Map()
  function windows(text,visit) {
    const words=subtitleKey(text).split(' ')
    for(let i=0;i<=words.length-width;i++) {
      const key=words.slice(i,i+width).join(' ')
      if(byStart.has(key)) visit(key)
    }
  }
  for(const cue of index.cues) {
    const first=subtitleKey(cue.text).split(' ').slice(0,width)
    if(first.length===width && first.every(w=>/^[a-z0-9%.-]+$/.test(w))) byStart.set(first.join(' '),cue)
  }
  if(!byStart.size) return result
  windows(index.joined,key=>occurrences.set(key,(occurrences.get(key)||0)+1))
  const owners=new Map()
  for(const p of paragraphs) windows(p.textContent,key=>owners.set(key,owners.has(key)?null:p))
  for(const [key,node] of owners) {
    if(node && occurrences.get(key)===1 && !result.has(node)) result.set(node,byStart.get(key))
  }
  return result
}
