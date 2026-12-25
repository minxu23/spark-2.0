// The right column holds the contents and the notes. It stays outside the article tree, so that saved marks and
// positions keep counting the same nodes. Episodes bring their own directory, see episode-rail.js.
let column=null
const columnHidden=()=>document.documentElement.style.getPropertyValue('--episodeFocus')==='1'
const relatedArticles=()=>document.getElementById('reader-related')

function noteList() {
  const root=make('section')
  root.id='reader-notes'
  root.setAttribute('aria-label','笔记')
  let all=false, current=null
  function item(note) {
    const target=document.getElementById(note.id)
    const row=make('div',null,'reader-note'), open=make('button')
    row.dataset.note=note.id
    open.append(make('span',note.quote,'note-quote'))
    if(note.comment) {
      const comment=make('span',null,'note-comment')
      comment.append(make('small','批注'),note.comment)
      open.append(comment)
    }
    open.disabled=!target
    open.title=target ? '定位原文' : note.label
    open.onclick=()=>jump(note.id)
    row.append(open)
    if(!target) row.append(make('small',note.label))
    if(target?.dataset.mine) {
      const edit=make('button',note.comment?'改批注':'写批注','note-edit')
      edit.onclick=()=>{ jump(note.id); target.click() }
      row.append(edit)
    }
    return row
  }
  function refresh() {
    const place=note=>document.getElementById(note.id)
    const sorted=[...notes].sort((a,b)=>{
      const x=place(a), y=place(b)
      if(!x || !y) return (x?0:1)-(y?0:1)
      return x===y ? 0 : x.compareDocumentPosition(y)&Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1
    })
    const shown=all || sorted.length<=4 ? sorted : sorted.filter((note,i)=>i<3 || note.id===current)
    const heading=make('div',null,'rail-heading')
    heading.append(make('strong','笔记'),make('span',notes.length ? notes.length+' 条' : ''))
    root.replaceChildren(heading,...shown.map(item))
    if(!notes.length && !document.documentElement.dataset.readOnly) root.append(make('p','选中正文，可以划线和写批注','rail-empty'))
    if(shown.length<sorted.length || all && sorted.length>4) {
      const more=make('button',all?'收起':'全部 '+sorted.length+' 条','note-more')
      more.onclick=()=>{ all=!all; current=null; refresh() }
      root.append(more)
    }
    fit()
  }
  // Below the article an empty list says nothing.
  function fit() { root.hidden=!notes.length && root.parentElement?.id!=='reader-rail' }
  function place(rail) {
    if(rail) { if(root.parentElement!==rail) rail.append(root) }
    else {
      const next=document.getElementById('reader-brief-end') || relatedArticles()
      document.querySelector('main').insertBefore(root,next)
    }
    fit()
  }
  function show(id) {
    current=id
    refresh()
    const row=[...root.querySelectorAll('.reader-note')].find(el=>el.dataset.note===id)
    if(!row) return
    row.scrollIntoView({block:'nearest'})
    row.classList.add('current')
    setTimeout(()=>row.classList.remove('current'),1600)
  }
  return {root,refresh,place,show}
}

// A mark in the text points at its note. When the column is closed, it is opened first.
// A narrow window shows the note over the text, so that the reader stays at the mark.
function noteOpener(wide,journal,overlay) {
  let waiting=null
  return {
    open(id) {
      document.querySelector('#subtitle-viewer[open]')?.close()
      if(!wide.matches) overlay.open(id)
      else if(columnHidden()) { waiting=id; bridge({type:'column',open:true}) }
      else journal.show(id)
    },
    placed() {
      if(waiting && !columnHidden()) { const id=waiting; waiting=null; journal.show(id) }
    }
  }
}

// In a narrow window the contents open over the text. The notes are then below the article.
function railOverlay(rail,journal) {
  const shown=()=>rail.classList.contains('open')
  let due=0
  function close() {
    if(!shown()) return
    rail.classList.remove('open')
    if(journal.root.parentElement===rail) journal.place(null)
  }
  function open(note) {
    rail.classList.add('open')
    if(note) { journal.place(rail); journal.show(note) }
  }
  document.addEventListener('pointerdown',e=>{ if(!rail.contains(e.target)) close() },true)
  document.addEventListener('keydown',e=>{
    if(e.key!=='Escape' || !shown()) return
    // The window would take an unused Escape as a step back.
    e.preventDefault()
    e.stopPropagation()
    close()
  },true)
  rail.addEventListener('click',e=>{ if(e.target.closest('.toc-link,.chapter-link,.reader-note button')) close() })
  return {
    open,toggle:()=>shown() ? close() : open(),
    // Leaving focus or the assistant changes the width a moment later. The contents then still open.
    request(narrow) { due=Date.now()+1000; if(narrow) open() },
    placed(narrow) { close(); if(narrow && Date.now()<due) open() }
  }
}

function relatedLink() {
  const link=make('button','相关推荐','toc-link')
  link.dataset.toc='related'
  link.hidden=!relatedArticles()
  return link
}

function readerColumn(model) {
  const root=document.documentElement
  const rail=make('section'), contents=make('div',null,'toc'), heading=make('div',null,'rail-heading')
  rail.id='reader-rail'
  rail.setAttribute('aria-label','目录和笔记')
  heading.append(make('strong',model.kind==='简报' ? '本期内容' : '目录'))
  const journal=noteList()
  rail.append(heading,contents)
  document.body.append(rail)
  root.classList.add('has-column')
  const wide=matchMedia('(min-width: 900px)')
  const overlay=railOverlay(rail,journal), opener=noteOpener(wide,journal,overlay)
  let entries=[], lock=null

  function headings() {
    const plain=text=>text.replace(/\s+/g,'')
    const list=[]
    for(const [index,part] of parts.entries()) {
      const label=part.root.querySelector(':scope > .part')
      if(label && parts.length>1) list.push({node:label,name:label.textContent,level:0})
      for(const node of part.root.querySelectorAll(':scope > :is(h1,h2,h3):not(.part),:scope > .translated-zh > :is(h1,h2,h3)')) {
        if(node.closest('.translation-hidden') || root.dataset.language==='both' && node.matches('.original-en')) continue
        const name=node.textContent.trim().replace(/\s+/g,' ')
        if(!name || !index && !list.length && plain(name)===plain(model.title)) continue
        list.push({node,name,level:Number(node.tagName[1])})
      }
    }
    // A long paper lists its main sections only.
    const levels=[...new Set(list.map(x=>x.level).filter(Boolean))].sort()
    const deepest=levels.findLast(level=>list.filter(x=>x.level<=level).length<=24) ?? levels[0]
    return list.filter(x=>!x.level || x.level<=deepest).map(x=>({...x,depth:x.level ? levels.indexOf(x.level) : 0}))
  }
  function refresh() {
    entries=[{node:null,name:'开头',depth:0},...headings()]
    contents.replaceChildren()
    if(relatedArticles()) entries.push({node:relatedArticles(),name:'相关推荐',depth:0,related:true})
    for(const entry of entries) {
      const link=entry.related ? relatedLink() : make('button',entry.name,'toc-link')
      link.title=entry.name
      link.style.setProperty('--depth',Math.min(2,entry.depth))
      link.onclick=()=>{
        if(entry.node) entry.node.scrollIntoView({block:'start'})
        else scrollTo(0,0)
        lock=entry
        spy()
      }
      entry.link=link
      contents.append(link)
    }
    heading.hidden=contents.hidden=entries.length<2
    spy()
  }
  // A short last section can't reach the top of the page, so the chosen entry stays marked until the reader scrolls.
  function spy() {
    let now=entries[0]
    for(const entry of entries.slice(1)) if(entry.node.getClientRects().length && entry.node.getBoundingClientRect().top<150) now=entry
    const extent=document.documentElement.scrollHeight-innerHeight
    if(extent>0 && scrollY>4 && scrollY>=extent-4) now=entries.at(-1)
    if(lock && entries.includes(lock)) now=lock
    for(const entry of entries) {
      if(entry===now) {
        if(!entry.link.hasAttribute('aria-current')) {
          entry.link.setAttribute('aria-current','true')
          if(rail.scrollHeight>rail.clientHeight) entry.link.scrollIntoView({block:'nearest'})
        }
      } else entry.link.removeAttribute('aria-current')
    }
  }
  function place() {
    const side=wide.matches && !columnHidden()
    root.classList.toggle('column-wide',side)
    journal.place(side ? rail : null)
    overlay.placed(!wide.matches)
    opener.placed()
    spy()
  }
  for(const type of ['wheel','keydown','pointerdown']) addEventListener(type,()=>{lock=null},{capture:true,passive:true})
  addEventListener('scroll',spy,{passive:true})
  addEventListener('resize',spy)
  wide.addEventListener('change',place)
  journal.refresh()
  place()
  refresh()
  return {
    place,refresh,refreshNotes:journal.refresh,showNote:opener.open,
    related() { place(); refresh() },
    toggle(open=false) {
      if(open) overlay.request(!wide.matches)
      else if(!wide.matches) overlay.toggle()
      else bridge({type:'column'})
    }
  }
}
