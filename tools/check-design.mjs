// Node 22+ and local Chrome. CDP uses anonymous pipes only.
import {spawn} from 'node:child_process'
import {mkdtempSync, mkdirSync, writeFileSync} from 'node:fs'
import {fileURLToPath} from 'node:url'
import {resolve} from 'node:path'
import assert from 'node:assert/strict'
process.chdir(fileURLToPath(new URL('../',import.meta.url)))
const out=resolve('.local/review')
mkdirSync(out,{recursive:true})
const chrome=spawn(process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
 ['--headless','--hide-scrollbars','--disable-background-networking','--disable-sync','--no-first-run','--no-default-browser-check','--remote-debugging-pipe','--user-data-dir='+mkdtempSync(out+'/profile-'),'about:blank'],
 {stdio:['ignore','ignore','inherit','pipe','pipe']})
let seq=0,buf='',sessionId, pending=new Map(),errors=[]
chrome.stdio[4].setEncoding('utf8').on('data',chunk=>{
 const messages=(buf+chunk).split('\0');buf=messages.pop()
 for(const m of messages){
  const {id,result,error,method,params}=JSON.parse(m)
  if(method==='Runtime.exceptionThrown') errors.push(params.exceptionDetails.exception?.description)
  if(!pending.has(id)) continue
  pending.get(id)(error,result);pending.delete(id)
 }
})
function call(method,params={}){
 return new Promise((ok,no)=>{
 const id=++seq,timeout=setTimeout(()=>no(Error(method+' timeout')),12000)
 pending.set(id,(e,r)=>{clearTimeout(timeout);e?no(Error(e.message)):ok(r)})
 chrome.stdio[3].write(JSON.stringify({id,method,params,sessionId})+'\0')
 })
}
async function run(expression){
 const r=await call('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true})
 if(r.exceptionDetails) throw Error(r.exceptionDetails.exception.description)
 return r.result.value
}
const base=new URL('../design/prototypes/apple/',import.meta.url)
const scenes=[['晨报',''],['分栏','variant=B'],['书架','page=书架'],['会议','meeting'],['阅读','read'],['笔记','read=笔记'],['助手','read=助手'],['复盘','page=复盘'],['我的','page=我的'],['专注','read=专注']]
const sizes=[[1440,900],[1260,820],[1024,768],[1194,834],[834,1194],[393,852],[320,680]]
async function open(file,width,height){
 await call('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:false})
 const url=new URL(file,base).href
 await call('Page.navigate',{url})
 for(let i=0;i<80;i++){
  if(await run('location.href==='+JSON.stringify(url)+'&&document.readyState==="complete"'))break
  await new Promise(r=>setTimeout(r,25))
 }
 await run('document.fonts.ready.then(()=>true)')
 assert.deepEqual(errors,[])
}
async function jumpToBrief(title){
 await run(`[...document.querySelectorAll('.briefJump')].find(button=>button.querySelector('span').textContent===${JSON.stringify(title)}).click()`)
}
async function shot(name){
 const data=Buffer.from((await call('Page.captureScreenshot')).data,'base64')
 writeFileSync(out+'/'+name+'.png',data)
}
try{
 const {targetId}=await call('Target.createTarget',{url:'about:blank'})
 sessionId=(await call('Target.attachToTarget',{targetId,flatten:true})).sessionId
 await call('Runtime.enable');await call('Page.enable')
 if(process.argv.includes('--shelves')){
  const {checkShelves}=await import('./check-shelves.mjs')
  await checkShelves({run,open,shot,errors})
 }else if(process.argv.includes('--mac')){
  const {readFileSync}=await import('node:fs')
  const click=selector=>run(`document.querySelector(${JSON.stringify(selector)}).click()`)
  await open('配色.html',1260,760)
  assert.equal(await run("document.querySelectorAll('.swatch code').length"),24)
  assert.ok(await run("document.documentElement.scrollHeight<=innerHeight"))
  assert.deepEqual(await run("[...document.querySelectorAll('[data-mode=dark] [data-color]')].filter(e=>['t','control','signal'].includes(e.dataset.color)).map(e=>e.textContent)"),['#779CE0','#6D93D8','#8DAEF0'])
  const lightPalette=await run("Object.fromEntries([...document.querySelectorAll('[data-mode=light] [data-color]')].map(e=>[e.dataset.color,e.textContent]))")
  assert.deepEqual(lightPalette,{
   bg:'#F0EEE9',side:'#E6E4DE',soft:'#FBFAF6',ink:'#292A28',mut:'#64635E',rule:'#D9D7D2',
   signal:'#155BD7',control:'#2050B0',t:'#1A4394',mark:'#F4DFAD',onControl:'#FFFFFF',gold:'#914B29'
  })
  await shot('蓝色配色方案')
  await run("document.querySelector('button[data-theme=green]').click()")
  assert.deepEqual(await run("[...document.querySelectorAll('[data-color=signal]')].map(x=>x.textContent)"),['#006E48','#74DEB1'])
  const spec=readFileSync(new URL('mac-scenes.js',base),'utf8')
  const states=await run('(()=>{'+spec+';return macScenes})()')
  for(const [w,h,dark] of [[1260,820,false],[1024,768,true]]){
   for(const [,id,title] of states){
    console.log(id,w)
    await open('Spark.html?mac='+id+(dark?'&dark':''),w,h)
    await run("new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>r(true))))")
    const bad=await run(`[...document.querySelectorAll('.bar,.work,.wrap,.start,dialog,.panel,.scroll')].filter(x=>x.clientWidth&&x.scrollWidth>x.clientWidth+1).map(x=>x.className)`)
    if(bad.length){
     console.log(await run(`[...document.querySelectorAll('#text,.readingSpread,.relatedReading,.paper,.relatedEntry')].map(e=>[e.className,e.clientWidth,e.scrollWidth,e.offsetLeft,getComputedStyle(e).gridTemplateColumns])`))
     await shot('Mac-布局复核')
    }
    assert.deepEqual(bad,[])
    if(id==='typeset'){
     await run('Promise.all(document.getAnimations().map(a=>a.finished)).then(()=>true)')
     assert.equal(await run("new Set([...document.querySelectorAll('.formatRange input[type=range]')].map(e=>e.getBoundingClientRect().x)).size"),1)
     assert.ok(await run("document.querySelector('#layoutHint').getBoundingClientRect().bottom<=document.querySelector('.formatPanel footer').getBoundingClientRect().top"))
    }
    if(id==='home'){
     const blue=dark?'rgb(119, 156, 224)':'rgb(21, 91, 215)'
     assert.equal(await run("getComputedStyle(document.querySelector('.brand svg')).color"),blue)
     assert.equal(await run("getComputedStyle(document.querySelector('.daily .line'),'::before').backgroundColor"),blue)
    }
    if(id==='start'){
     await run("document.querySelector('.bookArt').decode().then(()=>true)")
     assert.equal(await run("getComputedStyle(document.querySelector('.land .brand path')).fill===getComputedStyle(document.querySelector('.land .brand svg')).color"),true)
     assert.deepEqual(await run("[...document.querySelectorAll('.start .entry>svg:first-child')].map(x=>x.dataset.icon)"),['本机文件夹','团队服务器','云端空间'])
    }
    if(id==='split'){
     assert.deepEqual(await run("(()=>{const b=document.querySelector('.stream .row.on');return [getComputedStyle(b).borderRadius,getComputedStyle(b,'::before').top,getComputedStyle(b,'::before').width]})()"),['4px','12px','3px'])
    }
    if(['library','home','review','search','meetingShelf','public','square'].includes(id)){
     assert.ok(await run("document.querySelectorAll('.articleRow').length"),id)
     assert.equal(await run("[...document.querySelectorAll('.articleRow')].every(b=>b.querySelector('.between h3') && b.querySelector('.between small') && getComputedStyle(b.querySelector('p')).whiteSpace==='nowrap' && b.querySelector('p').offsetHeight<=23)"),true,id)
    }
    if(id==='library'){
     const visible=await run(`[...document.querySelectorAll('.resultLine')].filter(x=>x.getBoundingClientRect().bottom<=innerHeight).length`)
     console.log('完整条数',w,visible)
     assert.ok(visible>=6)
    }
    if(!dark||['sync','ai','home','brief','briefRead','quiet','start','split','typeset'].includes(id))await shot('Mac-'+id+(dark?'-深':''))
   }
  }
  await open('Spark.html?mac=home',1260,820)
  for(const tab of ['稍后再读','星标','报告','信息','播客','论文','剪藏','随手记']){
   await run("shelf("+JSON.stringify(tab)+")")
   assert.ok(await run("document.querySelector('.articleRow p')?.offsetHeight===22"),tab)
  }
  for(const [w,h] of [[1024,768],[1260,820],[1440,900]]){
   await open('Spark.html?mac=start',w,h)
   await run("document.querySelector('.bookArt').decode().then(()=>true)")
   assert.ok(await run(`(()=>{
    const img=document.querySelector('.bookArt'),rect=img.getBoundingClientRect()
    const height=Math.max(rect.height,rect.width*img.naturalHeight/img.naturalWidth)
    const anchor=parseFloat(getComputedStyle(img).objectPosition.split(" ")[1])/100
    return document.querySelector('.land h1').getBoundingClientRect().bottom < rect.y+height*.44-(height-rect.height)*anchor-24
   })()`),'标题须落在插画留白区')
   await shot('Mac-海边书房-'+w)
  }
  await open('Spark.html?mac=start&theme=green',1024,768)
  await run("document.querySelector('.bookArt').decode().then(()=>true)")
  assert.equal(await run("getComputedStyle(document.querySelector('.land .brand path')).fill"),'rgb(0, 110, 72)')
  await shot('Mac-首启绿色')
  await open('Spark.html?mac=split&theme=green',1260,820)
  await click('.stream .row[title*="当模型开始规划自己的推理过程"]')
  assert.equal(await run("document.querySelectorAll('.stream .row.on').length"),1)
  assert.equal(await run("getComputedStyle(document.querySelector('.stream .row.on'),'::before').backgroundColor"),'rgb(0, 110, 72)')
  await shot('Mac-分栏绿色')
  // 悬停只改变底色，不移动标题、时间或书架的加号。
  for(const [scene,selector,width] of [['home','.articleRow',1260],['home&dark','.articleRow',1024],['library','.resultLine',1024],['model','.work .entry',1260],['home','.articleRow',320]]){
   await call('Input.dispatchMouseEvent',{type:'mouseMoved',x:1,y:1})
   await open('Spark.html?mac='+scene,width,820)
   if(width<=740)await run(`document.querySelector('${selector}').scrollIntoView({block:'center',behavior:'instant'})`)
   const inspectRow=()=>run(`(()=>{
    const el=document.querySelector('${selector}'),r=el.getBoundingClientRect()
    const end=el.querySelector('.between small')||el.lastElementChild
    const label=el.querySelector('h3,b').getBoundingClientRect()
    const bg=getComputedStyle(el,'::before')
    return {pos:[label.left,label.top,end.getBoundingClientRect().right,r.height],x:r.x+40,y:r.y+r.height/2,
     margin:r.right-parseFloat(bg.right)-end.getBoundingClientRect().right,
     fill:bg.backgroundColor,hovered:el.matches(':hover'),overflow:el.closest('.scroll').scrollWidth>el.closest('.scroll').clientWidth}
   })()`)
   const old=await inspectRow()
   await call('Input.dispatchMouseEvent',{type:'mouseMoved',x:old.x,y:old.y})
   await run("Promise.all(document.getAnimations().map(a=>a.finished)).then(()=>true)")
   const hovered=await inspectRow()
   assert.ok(hovered.hovered,scene)
   assert.deepEqual(hovered.pos,old.pos)
   assert.equal(hovered.overflow,false)
   await shot('Mac-悬停-'+scene+'-'+width)
   if(scene==='home'&&width===1260){
    const {data}=await call('Page.captureScreenshot',{clip:{x:Math.floor(old.x-68),y:Math.floor(old.y-50),width:700,height:100,scale:1}})
    writeFileSync(out+'/时间留白.png',Buffer.from(data,'base64'))
   }
   assert.notEqual(hovered.fill,'rgba(0, 0, 0, 0)')
   assert.ok(hovered.margin>=12,scene)
  }
  await call('Input.dispatchMouseEvent',{type:'mouseMoved',x:1,y:1})
  for(const id of ['localOnly','local','server','cloud','split']){
   await open('Spark.html?mac='+id,1260,820)
   await run("go('今天')")
   if(id==='localOnly'){
    assert.equal(await run("!!document.querySelector('.quietNote') && !document.querySelector('.hero') && !/OCP|DeepMind|上周你问/.test(document.querySelector('.daily').innerText)"),true)
    assert.equal(await run("document.querySelector('.leadResume h2').innerText"),'继续阅读')
   }else{
    assert.equal(await run("getComputedStyle(document.querySelector('.daily .hero')).backgroundColor"),'rgba(0, 0, 0, 0)')
    assert.equal(await run("document.querySelector('.daily .rail h2').innerText"),'继续阅读')
   }
   await shot('Mac-今天-'+id)
   if(['server','cloud'].includes(id))assert.ok(readFileSync(out+'/Mac-今天-local.png').equals(readFileSync(out+'/Mac-今天-'+id+'.png')),id+' 今天应与本机一致')
   await run("document.querySelector('.leadResume .row,.daily .rail .desktop .row').click()")
   assert.equal(await run("idx"),id==='localOnly'?5:2)
   if(id==='localOnly')continue
   await run("back();document.querySelector('.daily .hero').click()")
   assert.equal(await run("idx"),0)
  }
  await open('Spark.html?mac=quiet',1260,820)
  assert.equal(await run("!document.querySelector('.hero')&&!!document.querySelector('.leadResume')&&!!document.querySelector('.daily .articleRow')"),true)
  for(const width of [1260,393,320]){
   await open('Spark.html'+(width===1260?'?mac=home':''),width,820)
   assert.match(await run("getComputedStyle(document.querySelector('.briefTitle strong')).fontFamily"),/PingFang/)
   await run("document.querySelector('.hero').click()")
   assert.match(await run("getComputedStyle(document.querySelector('.briefPaper h1')).fontFamily"),/PingFang/)
   assert.deepEqual(await run("['h2','.inference','.briefSources'].map(k=>document.querySelectorAll('.briefPaper '+k).length)"),[3,3,3])
   assert.equal(await run("document.querySelector('#text').scrollWidth<=document.querySelector('#text').clientWidth"),true)
   if(width===393)await shot('手机简报')
   await run("back()")
   await jumpToBrief('模型训练')
   await run("new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>r(true))))")
   assert.equal(await run("document.activeElement.id==='story-2'&&!briefRead"),true)
   await run("back()")
   await jumpToBrief('推理效率')
   const y=await run("document.querySelector('#text').scrollTop")
   assert.ok(y>0)
   await click('.briefSources .briefRef[title="当模型开始规划自己的推理过程"]')
   assert.equal(await run('idx'),1)
   await run('back()')
   assert.deepEqual(await run("[idx,document.querySelector('#text').scrollTop,briefRead]"),[0,y,false])
   await run('back()')
   assert.equal(await run("document.querySelectorAll('.briefJump').length"),2)
   await run("document.querySelector('.hero').click();document.querySelector('#text').scrollTo({top:10000,behavior:'instant'})")
   await run("new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>r(true))))")
   await run('back()')
   assert.equal(await run("!!document.querySelector('.briefDone')&&!document.querySelector('.briefJump')"),true)
   await run("document.querySelector('.briefDone').click();document.querySelector('.briefEnd button').click()")
   assert.equal(await run("page==='今天'&&!!document.querySelector('.briefDone')"),true)
  }
  await open('Spark.html?mac=library',1260,820)
  assert.equal(await run("getComputedStyle(document.body).getPropertyValue('--bg').trim()"),'#f0eee9')
  assert.equal(await run("getComputedStyle(document.body).getPropertyValue('--t').trim()"),'#1a4394')
  assert.equal(await run("getComputedStyle(document.body).getPropertyValue('--control').trim()"),'#2050b0')
  await run("shelfPick(2);mac('appearance')")
  await click('.swatches button[title="绿色"]')
  await run("modal.close()")
  assert.equal(await run("getComputedStyle(document.body).getPropertyValue('--t').trim()"),'#006e48')
  assert.equal(await run("document.querySelectorAll('.bundle .chosen').length"),1)
  await run("shelfPick(2)")
  await run('Promise.all(document.getAnimations().map(a=>a.finished)).then(()=>true)')
  await shot('Mac-绿色')
  for(const w of [1440,1260,1024]){
   await open('Spark.html?mac=article',w,820)
   const layout=await run(`(()=>{
    const a=document.querySelector('.paper p').getBoundingClientRect()
    const b=document.querySelector('.relatedReading').getBoundingClientRect()
    return [a.width,b.width,b.x>=a.right,b.y>a.bottom,document.querySelectorAll('.relatedEntry').length]
   })()`)
   console.log('阅读布局',w,layout)
   assert.equal(layout[0],666)
   assert.equal(layout[2],w>1024)
   assert.equal(layout[3],w===1024)
   assert.equal(layout[4],3)
   if(w===1024)await run("document.querySelector('#text').scrollTo({top:9999,behavior:'instant'})")
   await shot('Mac-阅读-'+w)
  }
  await open('Spark.html?mac=article',1260,820)
  await run("document.querySelector('#text').scrollTo({top:180,behavior:'instant'});document.querySelector('.saveRelated').click()")
  assert.equal(await run("document.querySelector('.saveRelated').getAttribute('aria-pressed')"),'true')
  await run("document.querySelector('.relatedLink').click();back()")
  assert.equal(await run("document.querySelector('#text').scrollTop"),180)
  await run("toggle('笔记')")
  assert.equal(await run("!!document.querySelector('.relatedReading')"),false)
  await run("toggle();toggle('助手')")
  assert.equal(await run("!!document.querySelector('.relatedReading')"),false)
  await run("toggle();toggleRelated()")
  assert.equal(await run("!!document.querySelector('.relatedReading')"),false)
  await run("toggleRelated()")
  assert.equal(await run("document.querySelector('#text').scrollTop"),180)
  await run("document.querySelector('[title=专注]').click()")
  assert.equal(await run("!!document.querySelector('.relatedReading')"),false)
  await open('Spark.html?mac=split',1260,820)
  assert.equal(await run("!!document.querySelector('.relatedReading')"),false)
  await open('Spark.html?mac=localOnly',1260,820)
  await run("openDoc(5)")
  assert.equal(await run("document.querySelectorAll('.relatedEntry').length"),1)
  await open('Spark.html?mac=solo',1260,820)
  assert.equal(await run("document.body.innerText.includes('团队成员')"),false)
  await run("mac('invite');mac('inviteGuest');mac('guestPending')")
  assert.equal(await run("modal.innerText.includes('待接受')"),true)
  await open('Spark.html?mac=access',1260,820)
  await click('dialog input[name="visibility"][value="指定成员"]')
  await run("modal.querySelector('.primary').click();modal.querySelector('.primary').click()")
  assert.equal(await run("document.querySelector('.articleOrigin').innerText.includes('林溪')"),true)
  await run("mac('access')")
  await click('dialog input[name="visibility"][value="仅自己"]')
  await run("mac('shareCheck');mac('applyAccess')")
  assert.equal(await run("document.querySelector('.articleOrigin').innerText.includes('仅自己')"),true)
  await open('Spark.html?mac=shared',1260,820)
  assert.equal(await run("document.querySelectorAll('.resultLine').length"),2)
  assert.equal(await run("document.querySelectorAll('.pick:disabled').length"),1)
  await run("document.querySelector('.pick:not(:disabled)').click();mac('compose');mac('ai')")
  assert.equal(await run("[...modal.querySelectorAll('select option')].find(option=>option.value==='云端模型')?.disabled"),true)
  await run("mac('runReview');mac('saveReview')")
  assert.equal(await run("modal.innerText.includes('保存到本机')"),true)
  await run("mac('members');mac('guest');mac('endGuest')")
  assert.equal(await run("document.body.innerText.includes('没有有效的访客')"),true)
  await run("mac('member0');mac('removeMember');mac('library');shelfAudience('shared')")
  assert.equal(await run("document.querySelectorAll('.resultLine').length"),1)
  assert.equal(await run("document.querySelectorAll('.bundle .chosen').length"),0)
  await open('Spark.html?mac=dispatch',1260,820)
  await run("mac('jobCheck');mac('queueJob');mac('cancelJob')")
  assert.equal(await run("modal.innerText.includes('已取消')"),true)
  await open('Spark.html?mac=library',1260,820)
  await run("shelfQuery('电力')")
  assert.equal(await run("new Set([...document.querySelectorAll('.resultLine')].map(e=>e.dataset.place)).size"),3)
  await click('.shelfTabs button[title="会议"]')
  assert.equal(await run("document.querySelectorAll('.resultLine').length"),1)
  await run("mac('filters');document.querySelector('#byLocation').value='cloud';mac('applyFilters')")
  assert.equal(await run("document.querySelectorAll('.resultLine').length"),0)
  await run("mac('clearFilters')")
  assert.equal(await run("document.querySelector('.shelfTabs .on').textContent"),'会议')
  await run("shelfKind('全部')")
  await run("for(const k of ['local','server','cloud']){shelfPlace(k);document.querySelector('.resultLine:last-child .pick').click()}")
  assert.equal(await run("document.querySelectorAll('.bundle .chosen').length"),3)
  await run("document.querySelector('.resultLine .row').click();back()")
  assert.equal(await run("document.querySelector('#findAll').value"),'电力')
  await run("mac('compose');mac('ai')")
  assert.equal(await run("modal.querySelectorAll('.chosen').length"),3)
  await run("modal.querySelector('.primary').click()")
  assert.equal(await run("document.querySelectorAll('.answer .full').length"),3)
  await run("mac('saveReview');chooseTarget('cloud');mac('savedReview')")
  assert.equal(await run("document.querySelector('.resultLine').dataset.place"),'cloud')
  await run("document.querySelector('.resultLine .row').click();document.querySelector('.paper .full').click();back()")
  assert.equal(await run("document.querySelectorAll('.paper .full').length"),3)
  await run("mac('empty');mac('capture');mac('memo');mac('captured')")
  assert.equal(await run("document.body.innerText.includes('对照算力成本')"),true)
  await open('Spark.html?mac=offline',1260,820)
  await run("mac('devices')")
  assert.equal(await run("modal.querySelector('h2').textContent"),'当前无法提交')
  await run("modal.close();mac('library');shelfPlace('server')")
  assert.equal(await run("document.querySelectorAll('.resultLine').length"),1)
  await run("capture();mac('memo')")
  assert.equal(await run("modal.querySelector('select').value"),'local')
  assert.equal(await run("modal.querySelector('option[value=server]')"),null)
  await open('Spark.html?mac=share',1260,820)
  await run("modal.querySelector('.primary').click()")
  assert.equal(await run("document.body.innerText.includes('每次验证')"),true)
  await open('Spark.html?mac=conflict',1260,820)
  await run("document.querySelector('.actions .primary').click()")
  assert.equal(await run("document.body.innerText.includes('原文件保持不变')"),true)
  assert.deepEqual(errors,[])
  // 拖拽途中往返，鼠标放开前正文和滑杆必须已经同步。
  await open('Spark.html?mac=typeset',1260,820)
  const [left,center,width]=await run("(()=>{const r=document.querySelector('#range-size').getBoundingClientRect();return [r.left,r.top+r.height/2,r.width]})()")
  const drag=(type,step)=>call('Input.dispatchMouseEvent',{type,x:left+9+(width-18)*step/18,y:center,button:'left',buttons:type==='mouseReleased'?0:1,clickCount:1})
  await drag('mousePressed',5)
  for(const step of [11,3,5]){
   await drag('mouseMoved',step)
   assert.deepEqual(await run("[document.querySelector('[data-value=size]').value,getComputedStyle(document.querySelector('.paper p')).fontSize]"),[String(14+step),(14+step)+'px'])
  }
  await drag('mouseReleased',5)
  const keyPress=async(key,windowsVirtualKeyCode)=>{
   for(const type of ['rawKeyDown','keyUp'])await call('Input.dispatchKeyEvent',{type,key,code:key,windowsVirtualKeyCode})
  }
  await run("document.querySelector('#range-size').focus()")
  await keyPress('ArrowRight',39)
  assert.equal(await run("document.querySelector('[data-value=size]').value"),'20')
  await run("document.querySelector('[data-value=line]').focus()")
  await call('Input.insertText',{text:'1.73'})
  await keyPress('Enter',13)
  assert.equal(await run("document.querySelector('#range-line').value"),'1.73')
  await run("document.querySelector('[data-value=width]').focus()")
  await call('Input.insertText',{text:'512'})
  await keyPress('Escape',27)
  assert.equal(await run("document.querySelector('[data-value=width]').value"),'666')
  await run("document.querySelector('[data-value=width]').focus()")
  await call('Input.insertText',{text:'999'})
  await keyPress('Enter',13)
  assert.equal(await run("document.querySelector('#range-width').value"),'920')
  await run("document.querySelector('[data-action=reset]').click()")
  await open('Spark.html?mac=typeset&theme=green',1260,820)
  await shot('Mac-绿色滑杆')
  // 调整版式时不关面板、不替换正文。重开后保留偏好，最后还原隔离浏览器里的示例值。
  await open('Spark.html?mac=article',1260,820)
  const adjust=(k,v)=>run(`(()=>{const el=document.querySelector('[data-field=${k}]');el.value='${v}';el.dispatchEvent(new Event('input',{bubbles:true}));return el.value})()`)
  const option=(k,i)=>click('[data-choice="'+k+'"][data-idx="'+i+'"]')
  const css=(sel,k)=>run(`getComputedStyle(document.querySelector('${sel}')).${k}`)
  assert.match(await css('.paper .mark','backgroundImage'),/rgb\(244, 223, 173\)/)
  await click('[title="阅读设置"]')
  console.log('字体',await run("Array.from(document.querySelector('#face-body').options,o=>o.textContent)"))
  await run("window.previewArticle=document.querySelector('.paper');true")
  assert.equal(await adjust('heading','han'),'han')
  assert.equal(await adjust('body','wen'),'wen')
  await run("document.fonts.ready.then(()=>true)")
  assert.equal(await run("[...document.fonts].filter(f=>f.family.startsWith('SparkPreview')&&f.status==='loaded').length"),2)
  assert.match(await css('.paper>h1','fontFamily'),/SparkPreviewHei/)
  assert.match(await css('.paper>h2','fontFamily'),/SparkPreviewHei/)
  assert.match(await css('.paper>p','fontFamily'),/SparkPreviewKai/)
  await adjust('size',21);await adjust('line',1.8);await adjust('width',632)
  assert.equal(await css('.paper>p','fontSize'),'21px')
  assert.equal(await css('.paper>p','lineHeight'),'37.8px')
  assert.equal(await css('.paper>p','width'),'632px')
  for(const [i,color] of ['rgb(240, 238, 233)','rgb(240, 238, 233)','rgb(255, 255, 255)','rgb(245, 232, 207)','rgb(32, 34, 39)'].entries()){
   await option('paper',i);assert.equal(await css('#text','backgroundColor'),color)
  }
  await option('paper',3);await option('align',1);await option('gap',0)
  assert.equal(await css('#text','backgroundColor'),'rgb(245, 232, 207)')
  assert.equal(await css('.paper>p','textAlign'),'justify')
  await run('Promise.all(document.getAnimations().map(a=>a.finished)).then(()=>true)')
  await shot('Mac-版式试读')
  await option('scale',2);await option('tint',1)
  assert.equal(await css('.paper>h1','color'),'rgb(26, 67, 148)')
  assert.equal(await css('.paper>h1','fontSize'),'40.8px')
  await option('split',1)
  assert.equal(await run("!!document.querySelector('.stream')&&!document.querySelector('.relatedReading')"),true)
  await option('split',0);await option('related',0)
  assert.equal(await run("!!document.querySelector('.relatedReading')"),false)
  await option('related',1)
  assert.equal(await run("!!document.querySelector('.relatedReading')&&previewArticle===document.querySelector('.paper')"),true)
  await run("document.querySelector('.paper>p:nth-of-type(2)').scrollIntoView({block:'start',behavior:'instant'})")
  const topY=()=>run("document.querySelector('.paper>p:nth-of-type(2)').getBoundingClientRect().top")
  const beforeY=await topY()
  await adjust('size',22)
  assert.ok(Math.abs((await topY())-beforeY)<2)
  await click('[data-action=close]')
  await open('Spark.html?mac=typeset',1024,768)
  assert.equal(await css('.paper>p','fontSize'),'22px')
  await click('[data-action=reset]')
  assert.equal(await css('.paper>p','fontSize'),'19px')
  await click('[data-action=fonts]')
  assert.equal(await run("document.querySelectorAll('.formatPanel a[href^=\"https://github.com/\"]').length"),5)
  // 用原型自带的字体子集模拟本地文件，不读取用户字体或发起下载。
  const sampleBytes=readFileSync(new URL('fonts/SparkPreviewKai.css',base),'utf8').split('base64,')[1].split(')')[0]
  await run(`(async()=>{
   const input=document.querySelector('#readFontFile'),dt=new DataTransfer()
   dt.items.add(new File([Uint8Array.from(atob('${sampleBytes}'),c=>c.charCodeAt(0))],'本地试排.ttf'))
   input.files=dt.files
   input.dispatchEvent(new Event('change',{bubbles:true}))
   for(let i=0;i<80&&!document.querySelector('[data-use]');i++)await new Promise(r=>setTimeout(r,25))
  })()`)
  await click('[data-for=heading]')
  assert.match(await css('.paper>h1','fontFamily'),/ReaderFile/)
  assert.doesNotMatch(await css('.paper>p','fontFamily'),/ReaderFile/)
  await click('[data-action=reset]')
  await click('[data-action=close]')
  await run("localStorage.setItem('spark.prototype.reader.v1',JSON.stringify({heading:'song',body:'song',size:19}))")
  await open('Spark.html?mac=home',1260,820)
  assert.match(await css('.briefTitle strong','fontFamily'),/PingFang/)
  await click('.hero')
  await click('[title="阅读设置"]')
  assert.equal(await run("document.querySelector('#face-heading').value"),'ping')
  await adjust('heading','han')
  await adjust('body','wen')
  assert.match(await css('.briefPaper h1','fontFamily'),/SparkPreviewHei/)
  assert.match(await css('.briefPaper p','fontFamily'),/SparkPreviewKai/)
  await click('[data-action=close]');await run('back()')
  assert.match(await css('.briefTitle strong','fontFamily'),/SparkPreviewHei/)
  assert.match(await css('.edition','fontFamily'),/SparkPreviewHei/)
  assert.equal(await css('.edition svg','color'),await css('.briefArrow','color'))
  await open('Spark.html?mac=briefRead',1260,820)
  assert.match(await css('.briefDone em','fontFamily'),/SparkPreviewHei/)
  await click('.briefDone');await click('[title="阅读设置"]')
  await click('[data-action=reset]');await click('[data-action=close]')
  await open('Spark.html?mac=appearance',1260,820)
  await run("mac('font')")
  await adjust('size',26)
  assert.equal(await css('.readerDemo .paper>p','fontSize'),'26px')
  await option('split',1)
  await shot('Mac-设置试读')
  await click('[data-action=reset]');await click('[data-action=close]')
  assert.equal(await run("modal.open&&modal.querySelector('h2').textContent"),'阅读与外观')
  await open('Mac.html',1500,990)
  await run("new Promise(r=>setTimeout(r,350))")
  await shot('Mac-总览')
  await run("document.querySelector('#next').click()")
  await run("new Promise(r=>setTimeout(r,200))")
  assert.equal(await run("document.querySelector('h1').textContent"),'统一搜索')
  console.log(states.length*2,'个 Mac 场景已检查')
 }else{
 let count=0
 for(const [w,h] of sizes){
 for(const [name,q] of scenes){
 if(w<=740&&['分栏','专注'].includes(name))continue
 const pad=[1194,834].includes(w)
 for(const dark of [false,true]){
 await open('Spark.html?'+q+(pad?'&pad':'')+(dark?'&dark':''),w,h)
 const state=await run(`(()=>{
 const box=s=>document.querySelector(s).getBoundingClientRect()
 return {bar:box('.bar').height,side:box('aside').width,brand:box('.brand svg').width,
 bad:[...document.querySelectorAll('.bar,.scroll,aside,.panel,.wrap,.paper,.grid,.bottom')].filter(x=>x.clientWidth&&x.scrollWidth>x.clientWidth+1).map(x=>x.className),
 missing:!!document.querySelector('path[d="undefined"]'),title:document.querySelector('h1')?.innerText, dark:document.body.classList.contains('dark')}
 })()`)
 const key=[name,w,dark?'深':'浅'].join('-')
 if(state.bad.length||state.missing||!state.title||state.bar!==(w<=740?50:60)||state.dark!==dark||
 (name==='晨报'&&(state.side!==(w<=740?0:w<=1170?176:212)||w>740&&state.brand!==26))) {
 console.error(key,state);process.exitCode=1
 }
 if((!dark&&[1440,1194,393].includes(w))||(dark&&w===1260)||(!dark&&w===1260&&name==='晨报'))await shot(key)
 count++
 }
 }
 }
 console.log(count,'个页面状态已检查')
 await open('Spark.html',1440,900)
 await run("document.querySelector('.hero').click(); document.querySelector('.bar .accent').click()")
 assert.equal(await run("!!document.querySelector('.panel textarea')"),true)
 await run("document.querySelector('.panel button').click(); document.querySelector('.bar button').click()")
 assert.equal(await run("!!document.querySelector('.hero')"),true)
 {
 await open('设计预览.html',1500,990);await shot('设计预览')
 await run("document.querySelector('#device').selectedIndex=1;show(0)")
 const {root}=await call('DOM.getDocument')
 const {nodeId}=await call('DOM.querySelector',{nodeId:root.nodeId,selector:'#file'})
 await call('DOM.setFileInputFiles',{nodeId,files:[out+'/晨报-1260-浅.png']})
 await run("new Promise(r=>setTimeout(r,300))")
 assert.equal(await run("document.querySelector('#native').hidden"),false)
 await run("document.querySelector('#clear').click()")
 await open('组件.html',1280,1060);await shot('组件规范')
 assert.equal(await run("document.querySelectorAll('#icons a').length"),26)
 }
 assert.deepEqual(errors,[])
 }
}finally{chrome.kill()}
