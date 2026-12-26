// 新增笔记保存在当前设备，原文只读。按稿件、段落、出现次数和上下文核对选区。
function occurrenceCount(text, quote) {
  if(!quote) return 0
  let i=0, count=0
  while((i=text.indexOf(quote,i))>=0) { i+=quote.length; count++ }
  return count
}
function textRanges(el,start,length) {
  const walker=document.createTreeWalker(el,NodeFilter.SHOW_TEXT)
  const result=[]
  let pos=0
  while(walker.nextNode()) {
    const node=walker.currentNode
    const a=Math.max(0,start-pos), b=Math.min(node.length,start+length-pos)
    if (b>a) {
      if(node.parentElement.closest('mark,button,code,.katex,sup,a,script,style')) return []
      result.push({node,a,b})
    }
    pos+=node.length
    if(pos>=start+length) break
  }
  return result
}
// 手机上划的只知道文字和前后文。只有一处完全相符时才放上去。
function located(mark,part) {
  const {quote,before,after}=mark, found=[]
  ;(parts[part]?.blocks ?? []).forEach((block,index)=>{
    const text=block.textContent
    for(let i=text.indexOf(quote);quote && i>=0;i=text.indexOf(quote,i+1)) {
      if(!text.slice(0,i).endsWith(before) || !text.slice(i+quote.length).startsWith(after)) continue
      found.push({...mark,block:index,start:i,total:occurrenceCount(text,quote),
        before:text.slice(Math.max(0,i-24),i),after:text.slice(i+quote.length,i+quote.length+24)})
    }
  })
  return found.length===1 ? found[0] : mark
}
function applyMark(mark,part) {
  if(mark.block===-2) mark=located(mark,part)
  const block=parts[part]?.blocks[mark.block], text=block?.textContent
  const {quote,start,before,after,total,id}=mark
  const found=block && text.slice(start,start+quote.length)===quote &&
    text.slice(Math.max(0,start-24),start)===before &&
    text.slice(start+quote.length,start+quote.length+24)===after && occurrenceCount(text,quote)===total
  const ranges=found ? textRanges(block,start,quote.length) : []
  const note={id,quote,label:ranges.length ? (mark.comment?'本机批注':'本机划线'):'原文已变化 · 待核对',comment:mark.comment}
  notes.push(note)
  ranges.forEach(({node,a,b},i)=>{
    const highlight=make('mark',node.data.slice(a,b))
    if(!i) { highlight.id=id; highlight.dataset.mine='1' }
    const middle=node.splitText(a)
    middle.splitText(b-a)
    middle.replaceWith(highlight)
    highlight.onclick=ev=>{
      ev.preventDefault()
      editNote(mark,part,highlight.getBoundingClientRect())
    }
    highlight.title=mark.comment || '添加批注'
  })
}
const tools = make('aside')
tools.hidden=true
document.body.append(tools)
function closeTools() { tools.hidden=true; tools.replaceChildren() }
function placeTools(rect) {
  tools.hidden=false
  tools.style.left=Math.max(8,Math.min(innerWidth-tools.offsetWidth-8,rect.left))+'px'
  tools.style.top=Math.max(8,Math.min(innerHeight-tools.offsetHeight-8,
    rect.top>tools.offsetHeight+15?rect.top-tools.offsetHeight-8:rect.bottom+8))+'px'
}
function action(text,callback) {
  const button=make('button',text)
  button.onclick=callback
  tools.append(button)
  return button
}
async function saveMark(mark,part) {
  if(tools.dataset.saving) return
  tools.dataset.saving='1'
  try {
    const previous=mark.id
    mark.id=await bridge({type:'saveMark',mark,part})
    if(previous) {
      const note=notes.find(n=>n.id===previous)
      if(note) {note.comment=mark.comment;note.label=mark.comment?'本机批注':'本机划线'}
      const el=document.getElementById(previous)
      if(el) el.title=mark.comment || '添加批注'
    } else applyMark(mark,part)
    closeTools()
    getSelection().removeAllRanges()
    column?.refreshNotes()
    await bridge({type:'notes',notes})
  } catch {
    tools.append(make('div','保存失败，请检查选区长度或本机存储空间。','message'))
  } finally {delete tools.dataset.saving}
}
function editNote(mark,part,rect) {
  closeTools()
  const field=make('textarea')
  field.placeholder='写下你的想法…'
  field.maxLength=8000
  field.defaultValue=mark.comment || ''
  tools.append(field,make('div','仅保存在本机，不修改原文件。','hint'))
  action('取消',()=>{if(!tools.dataset.saving) closeTools()})
  action('保存批注',()=>{
    if(field.value.trim()) {
      const updated={...mark,comment:field.value.trim()}
      saveMark(updated,part).then(()=>{if(tools.hidden)mark.comment=updated.comment})
    } else field.focus()
  })
  placeTools(rect)
  field.focus()
}
function pendingAnnotation() {
  const field=tools.querySelector('textarea')
  return tools.dataset.saving || (field && field.value!==field.defaultValue)
}
function preserveAnnotation(event) {
  if (!pendingAnnotation()) return false
  event.preventDefault()
  event.stopImmediatePropagation()
  const hint=tools.querySelector('.hint')
  if(hint) hint.textContent='请先保存或取消批注。'
  tools.querySelector('textarea')?.focus({preventScroll:true})
  return true
}
document.addEventListener('keydown',e=>{
  if(tools.hidden || e.isComposing) return
  if(e.key==='Escape') {
    if(!preserveAnnotation(e)) { e.preventDefault(); closeTools() }
  } else if(e.target.closest('#episode-nav') && e.key!=='Tab') preserveAnnotation(e)
},true)
for (const type of ['pointerdown','click','mouseup']) {
  document.addEventListener(type,e=>{
    if(tools.hidden || tools.contains(e.target)) return
    if(!preserveAnnotation(e) && type==='pointerdown') closeTools()
  },true)
}
document.addEventListener('mouseup',selectionTools)
document.addEventListener('keyup',e=>{
  if(episode?.verify && e.key==='Shift' && !pendingAnnotation() && tools.hidden) selectionTools(e,true)
})
function selectionTools(e,keyboard=false) {
  if(!ready || document.documentElement.dataset.readOnly || tools.contains(e.target)) return
  const selection=getSelection()
  if(!selection.rangeCount || selection.isCollapsed) return
  const range=selection.getRangeAt(0)
  const part=parts.findIndex(s=>s.root.contains(range.commonAncestorContainer))
  if(part<0) return
  const blocks=parts[part].blocks
  const block=blocks.findLastIndex(el=>el.contains(range.commonAncestorContainer))
  if(block<0) return
  const node=blocks[block], text=node.textContent, quote=range.toString()
  if(!quote.trim()) return
  const rect=range.getBoundingClientRect()
  closeTools()
  if(episode?.verify) {
    const verify=action('查看原话',()=>episode.verify(node))
    verify.setAttribute('aria-haspopup','dialog')
    placeTools(rect)
    if(keyboard) verify.focus({preventScroll:true})
  }
  if(quote.length>8192) return
  const prefix=document.createRange()
  prefix.selectNodeContents(node)
  prefix.setEnd(range.startContainer,range.startOffset)
  const start=prefix.toString().length
  const before=text.slice(Math.max(0,start-24),start), after=text.slice(start+quote.length,start+quote.length+24)
  const research=()=>{
    action('加入研究项目…',()=>{ closeTools(); bridge({type:'research',part,quote,before,after}) })
    placeTools(rect)
  }
  if(text.slice(start,start+quote.length)!==quote) return
  if(!textRanges(node,start,quote.length).length) { research(); return }
  const mark={id:'',quote,block,start,total:occurrenceCount(text,quote),comment:'',before,after}
  action('划线',()=>saveMark(mark,part)).title='仅保存在本机'
  action('写批注',()=>editNote(mark,part,rect))
  research()
}
