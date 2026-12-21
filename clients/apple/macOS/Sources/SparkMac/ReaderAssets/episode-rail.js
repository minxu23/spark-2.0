// Keep controls outside the Markdown tree. The block index, selections and translations
// must continue to refer to the same document nodes.
function episodeRail(row, meta, topics) {
  const rail=make('section'), chapters=make('div'), journal=make('section')
  rail.id='episode-rail'
  rail.setAttribute('aria-label','播客阅读辅助')
  const wide=matchMedia('(min-width: 970px)')
  const group=make('div',null,'episode-languages')
  group.setAttribute('role','group')
  group.setAttribute('aria-label','切换阅读语言')
  for(const [key,name] of [['zh','中文'],['en','英文'],['both','中英对照']]) {
    const button=make('button',name)
    button.dataset.mode=key
    button.onclick=()=>bridge({type:'episodeLanguage',mode:key})
    group.append(button)
  }
  row.append(group)
  const heading=make('div',null,'rail-heading')
  const count=make('span')
  const label=make('strong')
  heading.append(label,count)
  rail.append(heading,chapters,journal)
  if(topics?.length) {
    const section=make('section',null,'episode-topics')
    section.append(make('strong','本期话题'),make('div',topics.join('　·　')))
    rail.insertBefore(section,journal)
  }
  document.body.append(rail)
  function place() {
    const side=wide.matches && document.documentElement.style.getPropertyValue('--episodeFocus')!=='1'
    document.documentElement.classList.toggle('episode-wide',side)
    if(side) rail.insertBefore(meta,journal)
    else row.append(meta)
    const footer=document.getElementById('reader-related')
    if(footer) (side ? rail : document.querySelector('main')).append(footer)
  }
  wide.addEventListener('change',place)
  place()
  function refreshNotes() {
    journal.hidden=!notes.length
    journal.replaceChildren()
    const h=make('div',null,'rail-heading')
    h.append(make('strong','我的笔记'),make('span',notes.length+' 条'))
    journal.append(h)
    if(!notes.length) return
    for(const entry of notes) {
      const button=make('button',entry.comment || entry.quote,'rail-note')
      button.onclick=()=>jump(entry.id)
      button.disabled=!document.getElementById(entry.id)
      journal.append(button)
    }
  }
  refreshNotes()
  function update(headings,segments,available,times,navigate,shortTitle) {
    group.hidden=!available
    for(const button of group.children) button.setAttribute('aria-pressed',String(button.dataset.mode===document.documentElement.dataset.language))
    label.textContent=segments?'段落导航':'章节目录'
    count.textContent=headings.length+(segments?' 段':' 章')
    heading.hidden=!headings.length
    chapters.replaceChildren()
    headings.forEach((el,i)=>{
      const button=make('button',null,'chapter-link')
      const {full,caption,time:stamp}=episodeDirectoryTitle(el,segments,shortTitle)
      const seconds=times?.[i]
      const number=seconds!=null ? String(Math.floor(seconds/60)).padStart(2,'0')+':'+String(seconds%60).padStart(2,'0') : String(i+1).padStart(2,'0')
      const time=stamp?.padStart(5,'0') || number
      button.append(make('span',time),make('span',caption))
      button.setAttribute('aria-label',stamp ? full : time+' '+full)
      button.title=full+(el.closest('[hidden]')?' · 切换文稿并跳到此章节':'')
      button.onclick=()=>navigate(el)
      chapters.append(button)
    })
  }
  function active(index) {
    chapters.querySelector('[aria-current]')?.removeAttribute('aria-current')
    chapters.children[Math.max(0,index)]?.setAttribute('aria-current','true')
  }
  return {place,update,active,refreshNotes}
}
