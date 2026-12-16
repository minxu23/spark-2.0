// Mac 原型只在浏览器中保存排版参数。导入字体仅在本页使用。
function createReadingLayout({sample,stream,related}){
 const key='spark.prototype.reader.v1'
 const defaults={heading:'',body:'song',scale:1,tint:false,size:19,line:1.88,gap:1,width:666,align:'left',paper:'auto',split:false,related:true}
 const typefaces=new Map([
  ['song',['宋体','var(--serif)']],['wen',['霞鹜文楷','SparkPreviewKai,"Kaiti SC",serif']],
  ['han',['思源黑体','SparkPreviewHei,"PingFang SC",sans-serif']],
  ['ping',['苹方','"PingFang SC",sans-serif']],['system',['系统字体','-apple-system,sans-serif']]
 ])
 const systemFonts=[
  ['楷体','Kaiti SC','STKaitiSC-Regular'],['仿宋','STFangsong','FangSong'],
  ['圆体','Yuanti SC','STYuanti-SC-Regular'],['兰亭黑','Lantinghei SC','FZLTXHK--GBK1-0'],
  ['隶变','Libian SC','STLibianSC-Regular'],['魏碑','Weibei SC','Weibei-SC-Bold'],
  ['行楷','Xingkai SC','STXingkaiSC-Light'],['冬青黑体','Hiragino Sans GB','HiraginoSansGB-W3'],
  ['华文黑体','Heiti SC','STHeitiSC-Medium'],['思源宋体','Source Han Serif SC','SourceHanSerifSC-Regular'],
  ['霞鹜文楷屏幕阅读版','LXGW WenKai Screen','LXGWWenKaiScreen-Regular'],['朱雀仿宋','Zhuque Fangsong','ZhuqueFangsong-Regular']
 ]
 const downloads=[
  ['霞鹜文楷屏幕阅读版','笔画稍厚，适合小字号','lxgw/LxgwWenKai-Screen'],
  ['思源宋体','字重丰富，适合篇名与长文','adobe-fonts/source-han-serif'],
  ['朱雀仿宋','字形修长，适合散文与随笔','TrionesType/zhuque'],
  ['霞鹜文楷','示例已内置 · 获取完整字体','lxgw/LxgwWenKai'],
  ['思源黑体','示例已内置 · 获取完整字体','adobe-fonts/source-han-sans']
 ]
 const limits={size:[14,32,1],line:[1.35,2.5,.01],width:[480,920,2]}
 const choices={scale:[[.85,'小'],[1,'标准'],[1.2,'大']],tint:[[false,'同正文'],[true,'主题色']],align:[['left','左对齐'],['justify','两端对齐']],
  gap:[[.55,'小'],[1,'标准'],[1.55,'大']],line:[[1.55,'紧凑'],[1.88,'标准'],[2.15,'宽松']],
  width:[[540,'窄'],[666,'标准'],[820,'宽']],paper:[['auto','跟随'],['cloud','云舞白'],['white','纯白'],['warm','暖纸'],['dark','深色']],
  split:[[false,'单栏'],[true,'分栏']],related:[[false,'关闭'],[true,'显示']]}
 let settings={...defaults},drawer,demo,stored=true,overrideSplit=false,customCount=0,anchorTimer
 const root=()=>demo||app
 const text=()=>root().querySelector('#text')
 // 没有指定标题字体时，简报沿用界面标题的苹方，普通文章沿用宋体。
 const faceId=k=>settings[k]||(text()?.querySelector('.briefPaper')?'ping':'song')
 function updateBriefHeading(){
  document.body.style.setProperty('--brief-heading',typefaces.get(settings.heading||'ping')[1])
 }
 function load(){
  try{
   const saved=JSON.parse(localStorage.getItem(key)||'{}')
   // 旧版调整任意选项都会把默认宋体一并存入标题设置。
   if(saved.heading==='song'&&!saved.explicitHeading)saved.heading=''
   for(const [k,v] of Object.entries(saved)){
    if(Object.hasOwn(limits,k)?Number.isFinite(v)&&v>=limits[k][0]&&v<=limits[k][1]:
      ['heading','body'].includes(k)?typefaces.has(v):Object.hasOwn(choices,k)&&choices[k].some(([x])=>v===x))settings[k]=v
   }
  }catch{stored=false}
 }
 load()
 updateBriefHeading()
 function save(){
  const copy={...settings,explicitHeading:!!settings.heading}
  for(const k of ['heading','body'])if(copy[k].startsWith('file'))copy[k]=defaults[k]
  try{localStorage.setItem(key,JSON.stringify(copy))}catch{stored=false}
 }
 // 用本地字体名称试载。没有安装的字体只在「更多字体」中列出。
 const detected=Promise.all(systemFonts.map(async ([label,...names],i)=>{
  try{
   const face=new FontFace('ReaderLocal'+i,names.map(n=>'local("'+n+'")').join(','))
   await face.load()
   document.fonts.add(face)
   typefaces.set('local'+i,[label,face.family+',sans-serif'])
  }catch{}
 }))
 detected.then(()=>{
  // 本机字体检测完成后再恢复对应选项。
  try{
   const saved=JSON.parse(localStorage.getItem(key)||'{}')
   for(const k of ['heading','body'])if(/^local\d+$/.test(saved[k])&&typefaces.has(saved[k]))settings[k]=saved[k]
  }catch{}
  updateBriefHeading()
  if(drawer){refreshFonts();sync()}
  if(text())paint()
 })
 const split=()=>overrideSplit||settings.split
 function applyColors(el){
  el.dataset.sheet=settings.paper
  const night=settings.paper==='dark'||settings.paper==='auto'&&document.body.classList.contains('dark')
  const palette=night?SparkDesign.dark:SparkDesign.light
  const bg={warm:'#f5e8cf',white:'#fff',cloud:'#f0eee9'}[settings.paper]||palette.bg
  const theme=document.body.dataset.theme==='green'?(night?SparkDesign.greenDark:SparkDesign.green):palette
  for(const name of ['ink','mut','side','rule','soft','gold','mark'])el.style.setProperty('--'+name,palette[name])
  for(const name of ['t','signal','control','onControl'])el.style.setProperty('--'+name,theme[name])
  el.style.setProperty('--bg',bg)
  el.classList.toggle('nightSheet',night)
 }
 function paint(){
  const el=text()
  if(!el)return
  applyColors(el)
  const p=settings
  const css={heading:typefaces.get(faceId('heading'))[1],body:typefaces.get(p.body)[1],size:p.size+'px',scale:p.scale,
   title:p.tint?'var(--t)':'var(--ink)',line:p.line,gap:p.gap+'em',measure:p.width+'px',align:p.align}
  for(const [k,v] of Object.entries(css))el.style.setProperty('--read-'+k,v)
  measure()
 }
 function measure(){
  const el=text()
  if(!el)return
  el.classList.toggle('endLinks',el.clientWidth<settings.width+354)
  if(drawer){
   const hasLinks=!!el.querySelector('.relatedReading')
   const width=Math.round(el.querySelector('.paper>p')?.getBoundingClientRect().width||0)
   const note=drawer.querySelector('#layoutHint')
   if(note)note.textContent=(!stored?'偏好仅在本页有效':width<settings.width?'受窗口限制，当前正文宽 '+width+' 点':'正文宽 '+width+' 点')+
    (!demo&&(focusMode||panel)?' · 退出专注或侧栏后应用布局':!settings.related?'':split()?' · 分栏时隐藏推荐':hasLinks?el.clientWidth<settings.width+354?' · 推荐在文末':' · 推荐在右侧':' · 暂无推荐')
  }
 }
 const resize=new ResizeObserver(measure)
 new MutationObserver(()=>{if(text())applyColors(text())}).observe(document.body,{attributes:true,attributeFilter:['data-theme','class']})
 // 排版改变后让屏幕上方的同一段落保持原位。
 function remember(){
  const el=text()
  if(!el||el.scrollTop<2)return ()=>{}
  const top=el.getBoundingClientRect().top
  const block=[...el.querySelectorAll('.paper>p,.paper>h2,.paper>h1,.relatedEntry')].find(n=>n.getBoundingClientRect().bottom>top)
  const y=block?.getBoundingClientRect().top
  return ()=>{
   if(block?.isConnected&&el.isConnected)el.scrollTo({top:el.scrollTop+block.getBoundingClientRect().top-y,behavior:'instant'})
  }
 }
 function structure(){
  const el=text(),article=el.querySelector('.paper'),host=root()
  host.querySelector('.stream')?.remove()
  host.querySelector('#relatedToggle')?.remove()
  el.querySelector('.readingSpread')?.replaceWith(article)
  if(split()&&(demo||(!panel&&!focusMode))){
   const list=demo?[1,2,3,4,5].map(i=>row(i,true)).join(''):stream()
   el.insertAdjacentHTML('beforebegin','<div class="stream">'+head(!demo&&page==='今天'?'今天':'文章')+list+'</div>')
   if(demo)host.querySelectorAll('.stream .row').forEach((b,i)=>{b.disabled=true;b.classList.toggle('on',i===1)})
   const current=host.querySelector('.stream .on')
   if(current){
    const list=current.parentElement
    if(current.getBoundingClientRect().bottom>list.getBoundingClientRect().bottom)
     list.scrollTop=current.getBoundingClientRect().top-list.getBoundingClientRect().top-90
   }
  }else if(!demo)related(article,settings.related)
  else if(settings.related){
   const spread=document.createElement('div')
   spread.className='readingSpread'
   article.before(spread);spread.append(article)
   spread.insertAdjacentHTML('beforeend','<section class="relatedReading"><div class="between"><h2>相关阅读</h2></div>'+[5,7,0].map(i=>'<div class="relatedEntry"><div class="relatedLink"><small>'+data[i][1]+'</small><strong>'+data[i][2]+'</strong><span>'+data[i][3]+'</span></div></div>').join('')+'</section>')
  }
 }
 function mount(){
  structure();paint()
  resize.disconnect();resize.observe(text())
 }
 function change(k,v){
  const restore=remember()
  if(k==='reset'){settings={...defaults};overrideSplit=false}
  else{settings[k]=v;if(k==='split')overrideSplit=false}
  if(['split','related','reset'].includes(k))structure()
  if(k==='heading'||k==='reset')updateBriefHeading()
  paint();restore();save()
  if(drawer)sync()
  clearTimeout(anchorTimer)
  if(['heading','body','reset'].includes(k)){
   anchorTimer=setTimeout(()=>document.fonts.ready.then(restore),0)
  }
 }
 const fonts=selected=>[...typefaces].map(([id,[name]])=>'<option value="'+id+'" '+(id===selected?'selected':'')+'>'+esc(name)+'</option>').join('')
 function refreshFonts(){
  for(const k of ['heading','body']){
   const el=drawer.querySelector('#face-'+k)
   if(el)el.innerHTML=fonts(faceId(k))
  }
 }
 const face=(k,title)=>'<label class="formatRow">'+title+'<select id="face-'+k+'" data-field="'+k+'">'+fonts(faceId(k))+'</select></label>'
 const group=(k,label)=>'<div class="formatRow"><span>'+label+'</span><div class="formatSegments" role="group" aria-label="'+label+'">'+choices[k].map(([v,title],i)=>'<button data-choice="'+k+'" data-idx="'+i+'">'+title+'</button>').join('')+'</div></div>'
 function slider(k,title){
  const [min,max,step]=limits[k]
  const unit=k==='line'?'倍':'点'
  const bounds=`min="${min}" max="${max}" step="${step}"`
  return `<div class="formatRange">
   <label for="range-${k}">${title}</label>
   <input id="range-${k}" data-field="${k}" type="range" ${bounds}>
   <label class="rangeValue"><input type="number" inputmode="${k==='line'?'decimal':'numeric'}" aria-label="${title}（${unit}）" data-value="${k}" ${bounds}>${unit}</label>
  </div>`
 }
 const rangeNumber=(k,v)=>k==='line'?v.toFixed(2):String(v)
 function commitNumber(input){
  const k=input.dataset.value
  // 复用原生滑杆的上下限与步长。空值或无法解析的输入恢复原值。
  const slider=drawer.querySelector('#range-'+k)
  if(Number.isFinite(input.valueAsNumber))slider.value=input.value
  if(slider.valueAsNumber!==settings[k])change(k,slider.valueAsNumber)
  input.value=rangeNumber(k,settings[k])
 }
 function sync(){
  for(const el of drawer.querySelectorAll('[data-field]')){
   const v=el.dataset.field==='heading'?faceId('heading'):settings[el.dataset.field]
   if(el.value!==String(v))el.value=v
   if(el.type==='range'){
    el.style.setProperty('--progress',(v-el.min)/(el.max-el.min)*100+'%')
    el.setAttribute('aria-valuetext',rangeNumber(el.dataset.field,v)+(el.dataset.field==='line'?' 倍':' 点'))
   }
  }
  for(const el of drawer.querySelectorAll('[data-choice]')){
   const k=el.dataset.choice
   el.setAttribute('aria-pressed',choices[k][el.dataset.idx][0]===(k==='split'?split():settings[k]))
  }
  for(const el of drawer.querySelectorAll('[data-value]')){
   const k=el.dataset.value
   if(el!==document.activeElement)el.value=rangeNumber(k,settings[k])
  }
  for(const k of ['heading','body']){
   const menu=drawer.querySelector('#face-'+k)
   if(menu)menu.style.fontFamily=typefaces.get(faceId(k))[1]
  }
  const temporary=[settings.heading,settings.body].some(id=>id.startsWith('file'))
  const status=drawer.querySelector('footer small')
  if(status)status.textContent=temporary?'导入字体仅本页有效':stored?'自动保存':'仅本页有效'
  measure()
 }
 function mainControls(){
  drawer.innerHTML=`<header><h2>阅读版式</h2><button class="accent" data-action="close">完成</button></header>
   <div class="formatScroll">
   <section>${face('heading','标题字体')}${group('scale','标题大小')}${group('tint','标题颜色')}</section>
   <section>${face('body','正文字体')}${slider('size','正文字号')}${group('align','正文对齐')}
   <button class="accent moreFonts" data-action="fonts">${icon('收录',16)}更多字体与下载</button></section>
   <section>${group('line','行距')}${slider('line','自定义行距')}${group('gap','段间距')}${group('width','正文宽度')}${slider('width','自定义宽度')}</section>
   <section><div class="paperOptions" role="group" aria-label="阅读背景">${choices.paper.map(([v,title],i)=>`<button data-choice="paper" data-idx="${i}"><i class="tone-${v}"></i>${title}</button>`).join('')}</div>
   ${group('split','阅读布局')}${group('related','相关阅读')}<small id="layoutHint" aria-live="polite"></small></section>
   </div><footer><button data-action="reset">恢复默认</button><small>${stored?'自动保存':'仅本页有效'}</small></footer>`
  sync()
 }
 function moreFonts(){
  drawer.innerHTML=`<header><button class="accent" data-action="return">‹ 返回</button><h2>更多字体</h2><button data-action="close" class="accent">完成</button></header>
   <div class="formatScroll"><section><h3>从文件试用</h3><p>选择 TTF、OTF 或 WOFF 字体。仅在当前页面加载，不上传。</p>
   <input type="file" hidden id="readFontFile" accept=".otf,.ttf,.woff,.woff2">
   <button class="border" data-action="import">选择字体文件…</button>
   <div id="fontMessage" role="status"></div></section>
   <section><h3>开源字体</h3><p>在发布页下载并解压，再选择字体文件。</p>
   ${downloads.map(([name,desc,repo])=>`<a href="https://github.com/${repo}/releases" target="_blank" rel="noopener noreferrer"><b>${name} ↗</b><small>${desc}</small></a>`).join('')}</section>
   <section><h3>系统字体</h3><p>已安装的字体会出现在标题和正文菜单里。其他字体可在 Mac「字体册」中添加。</p>
   <small>${systemFonts.filter((f,i)=>!typefaces.has('local'+i)).map(f=>f[0]).join('、')}</small></section></div>`
 }
 async function importFont(file){
  if(!file)return
  const message=drawer.querySelector('#fontMessage')
  try{
   const id='file'+(++customCount),name=file.name.replace(/\.[^.]+$/,'')
   const face=new FontFace('ReaderFile'+customCount,await file.arrayBuffer())
   await face.load()
   if(!message.isConnected)return
   document.fonts.add(face)
   typefaces.set(id,[name,face.family+',sans-serif'])
   message.innerHTML='<p>'+esc(name)+'</p><button class="border" data-use="'+id+'" data-for="heading">用作标题</button> <button class="border" data-use="'+id+'" data-for="body">用作正文</button>'
  }catch{message.textContent='无法读取这个字体，请选择解压后的字体文件。'}
 }
 function close(){
  if(!drawer)return
  clearTimeout(anchorTimer)
  const restore=remember()
  drawer.remove();drawer=null
  document.body.classList.remove('formatOpen')
  if(demo){resize.disconnect();demo.remove();demo=null;app.inert=false;mac('appearance');return}
  measure();restore()
  const aa=app.querySelector('[title="阅读设置"]')
  aa?.setAttribute('aria-expanded','false');aa?.focus({preventScroll:true})
 }
 function open(showFonts=false,preview=false){
  if(drawer)return close()
  modal.close()
  if(preview&&!text()){
   demo=document.createElement('main')
   demo.className='readerDemo'
   demo.innerHTML='<div class="bar"><b>阅读预览</b><small>示例文章</small></div><div class="split">'+sample()+'</div>'
   document.body.append(demo);app.inert=true
   mount()
   demo.querySelectorAll('button').forEach(b=>b.disabled=true)
  }
  if(!text())return
  const restore=remember()
  drawer=document.createElement('section')
  drawer.className='formatPanel'
  drawer.setAttribute('aria-label','阅读版式')
  document.body.append(drawer);document.body.classList.add('formatOpen')
  app.querySelector('[title="阅读设置"]')?.setAttribute('aria-expanded','true')
  if(showFonts)moreFonts();else mainControls()
  drawer.addEventListener('focusin',e=>{
   if(e.target.dataset.value)e.target.select()
  })
  drawer.addEventListener('focusout',e=>{
   if(e.target.dataset.value&&drawer?.contains(e.target))commitNumber(e.target)
  })
  drawer.addEventListener('input',e=>{
   const k=e.target.dataset.field
   if(k)change(k,e.target.type==='range'?Number(e.target.value):e.target.value)
  })
  drawer.addEventListener('change',e=>{if(e.target.type==='file')importFont(e.target.files[0])})
  drawer.addEventListener('click',e=>{
   const btn=e.target.closest('button')
   if(!btn)return
   const {choice,idx,action,use,for:target}=btn.dataset
   if(choice)change(choice,choices[choice][idx][0])
   if(use){change(target,use);mainControls()}
   if(action==='reset')change('reset')
   if(action==='close')close()
   if(action==='fonts')moreFonts()
   if(action==='return')mainControls()
   if(action==='import')drawer.querySelector('input[type=file]').click()
  })
  restore()
  drawer.tabIndex=-1;drawer.focus({preventScroll:true})
 }
 document.addEventListener('keydown',e=>{
  if(!drawer)return
  const field=e.target.dataset?.value
  if(field&&(e.key==='Enter'||e.key==='Escape')){
   e.preventDefault();e.stopImmediatePropagation()
   if(e.key==='Escape')e.target.value=settings[field]
   e.target.blur()
   return
  }
  if(e.key==='Escape'){
   e.preventDefault();e.stopImmediatePropagation()
   if(drawer.querySelector('#readFontFile'))mainControls();else close()
  }else if(e.metaKey||e.ctrlKey)e.stopImmediatePropagation()
 },true)
 return {open,mount,active:()=>!!drawer,forceSplit:()=>{overrideSplit=true},
  beforeRender(){if(drawer)close();if(!reader)overrideSplit=false;resize.disconnect()},
  toggleRelated:()=>change('related',!settings.related)}
}
