// 可独立打开 Spark.html?mac=home。资料操作仅影响本标签页，阅读版式偏好保存在浏览器本地。
if (q.has('mac')) {
 const style=document.createElement('link')
 style.rel='stylesheet';style.href='mac.css';document.head.append(style)
 const readingStyle=style.cloneNode()
 readingStyle.href='reading-layout.css';document.head.append(readingStyle)
 document.body.classList.add('mac')
 const original={render,go,info,library,openDoc,ask,paper,review}
 const scenario=q.get('mac')
 const types={
  local:['个人笔记库','这台 Mac','书架','文稿 / Spark'],
  server:['Spark Team','Spark Team','侧栏','工作室 Mac mini'],
  cloud:['云端私人空间','Spark Cloud','我的','云端账号 · 青禾']
 }
 let mode=['desk','cloud','public','square','account','export','closing','login','session','transfer','private'].includes(scenario)?'cloud':
          ['server','offline','pair'].includes(scenario)?'server':'local'
 let linked=['linked','sync','conflict','share','disconnect','highlights'].includes(scenario)
 let offline=scenario==='offline',expired=scenario==='session',conflict=scenario==='conflict'
 let view='',notice='',shared=false,clipShared=false,followed=true,highlights=false,paused=false,empty=false,closing=false
 let fresh=false
 let model='本机模型',connectionTarget='',jobDone=false
 data[7][2]='推理成本下降，电力需求也会下降吗？'
 data[7][3]='比较单次请求的耗电量和全年请求总量。'
 bodyText[7]='如果每次推理用电减半，但请求量增至三倍，总用电仍会增加一半。'
 data[5][3]='电力接入周期、用电曲线和选址，开始影响新一轮投资。'
 const seed=data.map(x=>[...x])
 const name=()=>types[mode][0], cloud=()=>mode==='cloud', online=()=>!offline&&!expired
 const status=()=>view==='missing'?'访问中断':expired?'登录已过期':offline?'离线 · 只读':conflict?'1 项待核对':paused?'更新已暂停':[true,serverEnabled,cloudEnabled].filter(Boolean).length+' 个位置'
 const action=(label,fn,cls='',key='')=>b(key,label,fn,cls)
 const link=(label,id,key='展开')=>action(label,"mac('"+id+"')",'full',key)
 const entry=(key,title,desc,id,tail='')=>action('<span><b>'+title+'</b><small>'+desc+'</small></span><em>'+tail+'</em>'+icon('展开',14),"mac('"+id+"')",'entry',key)
 const section=t=>'<h2>'+t+'</h2>'
 const intro=t=>'<p class="intro">'+t+'</p>'
 const record=t=>'<div class="record">'+t+'</div>'
 const warn=t=>'<div class="notice">'+t+'</div>'
 const flow=(t,a,c='primary')=>action(t,"mac('"+a+"')",c)
 const sheet=(title,body,label,next,cls='primary')=>dialog(title,body+(label?'<div class="actions">'+action('取消','modal.close()')+flow(label,next,cls)+'</div>':''))
 const work=(title,body,rail,meta='')=>head(title,meta||name())+'<div class="work"><div>'+body+'</div><div class="rail">'+rail+'</div></div>'
 const own=()=>originText(idx)+' · '+team.caption(idx)
 // 一条资料记录只有一个稳定编号。位置用于筛选，缓存不产生第二条记录。
 const locations={all:'全部',local:'本机',server:'Spark Team',cloud:'云端'}
 const origin=['local','cloud','server','cloud','server','local','local','cloud','local','server']
 const locationOf=i=>origin[i]||'local'
 const picked=new Set()
 const references=new Map()
 let audience='all',query='',place='all',kindFilter='',destination='local',cloudEnabled=true,serverEnabled=true
 let evidence=[], pending=[],operation='',reportText=''
 const available=k=>k==='local'||(k==='server'?serverEnabled:cloudEnabled)
 const writable=k=>available(k)&&!(k==='server'&&offline||k==='cloud'&&expired)
 const readable=i=>team.accessible(i)&&available(locationOf(i))&&(writable(locationOf(i))||[1,2].includes(i))
 const team=teamDesign({work,section,entry,link,flow,sheet,intro,warn,record,scenario,
  prune:()=>{for(const i of picked)if(!readable(i))picked.delete(i)
   if(evidence.some(i=>!readable(i))){reply='';reportText='';evidence=[]}
   pending=[]
  },online:()=>writable('server'),canRun:writable,inTeam:i=>locationOf(i)==='server',refresh:()=>render()})
 const ids=()=>{
  const visible=data.map((d,i)=>i).filter(i=>(!fresh||i>=seed.length||locationOf(i)!=='local')&&readable(i))
  return hasBrief(visible)?visible:visible.filter(i=>i!==0)
 }
 todayIds=ids
 const scopeText=list=>Object.keys(locations).slice(1).map(k=>{
  const count=list.filter(i=>locationOf(i)===k).length
  return count?locations[k]+' '+count+' 篇':''
 }).filter(Boolean).join('　·　')
 const originText=i=>locations[locationOf(i)]+(!writable(locationOf(i))?' · 离线副本':'')
 const materialList=(list,editable=true)=>'<div class="previewList">'+list.map(i=>'<div class="chosen"><span><small>'+originText(i)+'　·　'+data[i][0]+'</small>'+data[i][2]+'</span>'+(editable?action('',"shelfPick("+i+")",'','关闭'):'')+'</div>').join('')+'</div>'
 function pickButton(i){
  if(!team.canUse(i))return '<button disabled class="pick" title="分享者只允许阅读">仅阅读</button>'
  const on=picked.has(i)
  const title=(on?'移出复盘':'加入复盘')+' · '+data[i][2]
  return '<button class="pick" aria-label="'+title+'" title="'+title+'" aria-pressed="'+on+'" onclick="shelfPick('+i+')">'+(on?'✓':icon('收录',16))+'</button>'
 }
 const kinds=['全部','星标','稍后再读','剪藏','论文','会议','播客','信息','随手记','简报','报告']
 rowContext=i=>[team.group(i)==='shared'?team.caption(i):'',!writable(locationOf(i))?'离线副本':''].filter(Boolean).join(' · ')
 const filterSummary=()=>[audience!=='all'&&team.labels[audience],place!=='all'&&locations[place]].filter(Boolean).join(' · ')
 function categoryBar(){
  const summary=filterSummary()
  const tabs=kinds.map(t=>action(t,"shelfKind('"+t+"')",(kindFilter||'全部')===t?'on':'')).join('')
  return '<nav class="shelfTabs" aria-label="内容分类">'+tabs+'</nav>'+
   (serverEnabled||cloudEnabled||linked?action(summary?'筛选 · '+[audience,place].filter(x=>x!=='all').length:'筛选',"mac('filters')",summary?'on':'inline','设置'):'')
 }
 function showFilters(){
  const menu=(key,title,labels,keys,value)=>'<label class="scope">'+title+'<select class="field" id="'+key+'" style="width:65%;margin:0">'+keys.map(k=>'<option value="'+k+'" '+(value===k?'selected':'')+'>'+labels[k]+'</option>').join('')+'</select></label>'
  sheet('筛选资料',menu('byOwner','资料归属',team.labels,['all','mine','shared','public'].filter(k=>k!=='shared'||team.teamMode&&serverEnabled),audience)+
   menu('byLocation','存储位置',locations,Object.keys(locations).filter(k=>k==='all'||available(k)),place)+
   intro('只改变当前列表，保留关键词、内容分类和复盘选材。')+flow('重置归属和位置','clearFilters','inline'),'应用筛选','applyFilters')
 }
 function collectionRows(){
  const filterText=query.trim().toLowerCase()
  const matches=ids().sort((a,b)=>(a>=seed.length?-a:a)-(b>=seed.length?-b:b))
   .filter(i=>kindFilter==='星标'?stars.has(i):kindFilter==='稍后再读'?later.has(i):!kindFilter||kindOf(i)===kindFilter)
   .filter(i=>place==='all'||locationOf(i)===place)
   .filter(i=>audience==='all'||team.group(i)===audience)
   .filter(i=>[...data[i],kindOf(i),bodyText[i]||''].join(' ').toLowerCase().includes(filterText))
  const lines=matches.map(i=>'<div class="resultLine" data-place="'+locationOf(i)+'">'+row(i)+pickButton(i)+'</div>').join('')
  return '<div class="shelfCount filterGroup"><span>'+matches.length+' 篇'+(filterText?'匹配资料':'资料')+'　·　最近更新</span>'+
   (filterSummary()?flow(filterSummary()+'　×','clearFilters','inline'):'')+
   (kindFilter==='会议'?action('查看会议封面',"shelf('会议')",'inline','会议'):'')+'</div>'+
   (!online()?intro('结果只含可访问的资料和已缓存的副本。'):'')+
   (lines||'<div class="empty">'+intro('没有找到匹配的资料。')+flow('清空筛选','library','border')+'</div>')
 }
 function bundle(){
  const list=[...picked]
  return '<div class="bundle'+(list.length?'':' emptyBundle')+'"><h2>'+icon('spark',19)+'本次复盘'+(list.length?'　'+list.length:'')+'</h2>'+
  (list.length?materialList(list)+'<p>'+scopeText(list)+'</p>'+flow('带到复盘','compose'): '<p>点文章旁的 ＋，加入本次复盘。</p>')+'</div>'+
  (ids().includes(2)?'<h3>继续阅读</h3>'+action('<span><b>'+data[2][2]+'</b><span class="line" style="display:block"></span><small>已读 63%　·　接着读 →</small></span>',"resume()",'continueShelf'):'')+(linked||cloudEnabled?'<h3>发现</h3>'+link('公共订阅','public','今天')+link('广场','square','我的'):'')
 }
 function shelfPage(){
  return '<div class="shelfTitle"><h1>书架</h1><label class="findAll">'+icon('搜索')+'<input type="search" id="findAll" aria-label="搜索全部资料" placeholder="搜索标题、正文或关键词" value="'+esc(query).replaceAll('"','&quot;')+'" oninput="shelfQuery(this.value)"><kbd>⌘ K</kbd></label></div>'+
   '<div class="categoryBar">'+categoryBar()+'</div><div class="collection"><div id="shelfRows">'+collectionRows()+'</div><div class="shelfRail">'+bundle()+'</div></div>'
 }
 function refreshShelf(){
  const list=document.querySelector('#shelfRows')
  if(list){document.querySelector('.categoryBar').innerHTML=categoryBar();list.innerHTML=collectionRows();document.querySelector('.shelfRail').innerHTML=bundle()}
  else render()
 }
 window.shelfQuery=v=>{query=v;refreshShelf()}
 window.shelfKind=v=>{kindFilter=v==='全部'?'':v;refreshShelf();document.querySelector('.shelfTabs .on')?.focus({preventScroll:true})}
 window.shelfAudience=k=>{audience=k;refreshShelf()}
 window.shelfPlace=k=>{place=k;refreshShelf()}
 window.shelfPick=i=>{
  if(picked.has(i))picked.delete(i);else if(readable(i)&&team.canUse(i))picked.add(i)
  if(modal.open){if(!picked.size){modal.close();render()}else confirmScope(operation);return}
  refreshShelf()
 }
 function openCollection(location='all',text=''){
  query=text;audience='all';place=location;kindFilter='';variant='A';go('书架')
 }
 function confirmScope(op){
  operation=op
  pending=reader||document.querySelector('#text')?[idx]:[...picked]
  if(!pending.length)return sheet('选择复盘资料',intro('从书架选择资料，再核对处理位置。'),'去书架选择','choose')
  if(!pending.every(readable))return sheet('资料暂不可用',intro('请重新连接来源或调整复盘材料。'),'调整材料','choose')
  if(pending.some(i=>!team.canUse(i)))return sheet('仅允许阅读',intro('分享者未授权把这份资料交给模型。私人笔记仍归你自己。'))
  const localOnly=pending.some(i=>team.group(i)==='shared')
  const processor=localOnly?'本机模型':model
  sheet('确认复盘范围',intro(scopeText(pending))+materialList(pending,!reader&&!document.querySelector('#text'))+
   '<label class="scope">处理位置<select class="field" style="width:60%;margin:0" onchange="setProcessor(this.value)"><option '+(processor==='本机模型'?'selected':'')+'>本机模型</option><option '+(localOnly?'disabled ':'')+(processor!=='本机模型'?'selected':'')+'>云端模型</option></select></label>'+
   (processor==='本机模型'?intro(localOnly?'共享材料只允许本机复盘。云端模型不可选。':'在本机处理选中资料的相关段落。'):warn('向云端模型发送问题、所选标题和相关段落。可能产生费用，金额未知。'))+
   '<small>排除保险箱和未选资料。原型只生成示例，无网络请求。</small>',op==='send'?'发送示例问题':'生成示例复盘','runReview')
 }
 window.setProcessor=v=>{model=v;confirmScope(operation)}
 const cited=list=>list.map(i=>!readable(i)?intro('来源暂不可用'):action(data[i][2]+'　·　'+originText(i),'openDoc('+i+')','full accent','报告')).join('')
 function reviewAnswer(){
  return '<div class="answer">'+(promptText?'<small>你</small><p>'+esc(promptText)+'</p>':'')+'<b class="accent">'+icon('spark')+' '+userName()+'</b><p>'+reportText+'</p><small>引用资料　·　'+evidence.length+' 篇</small>'+cited(evidence)+flow('保存报告','saveReview','border')+'</div>'
 }
 function targetPicker(){
  if(connectionTarget==='saveReview'&&evidence.some(i=>team.group(i)==='shared')){
   destination='local'
   return record('保存到本机　·　仅自己可见')+intro('包含仅限本机处理的共享材料，报告也保留在本机。')
  }
  return '<label class="scope">保存到<select class="field" style="width:65%;margin:0" onchange="chooseTarget(this.value)">'+['local','server','cloud'].filter(writable).map(k=>'<option value="'+k+'" '+(destination===k?'selected':'')+'>'+locations[k]+(k==='cloud'?'私人空间':'')+'</option>').join('')+'</select></label>'+
   (destination==='local'?intro('仅保存到这台 Mac。'):warn('将所选内容上传到'+locations[destination]+'，默认仅自己可见。'))
 }
 window.chooseTarget=v=>{destination=v;mac(connectionTarget)}
 function welcome(){
  app.className='';app.innerHTML='<div class="start"><section class="land"><div class="brand">'+icon('spark',26)+' Spark</div><h1>从你的资料，<br>开始阅读。</h1><img class="bookArt" src="海边书房.png" alt=""></section><section><h2>把资料加入书架</h2>'+intro('先添加一个来源。以后可以在同一个书架里查找所有资料。')+
  entry('本机文件夹','打开本机笔记库','使用已有 Markdown 文件夹，或新建一个空库。','folder')+
  entry('团队服务器','连接 Spark Team','访问另一台设备上由你管理的资料库。','pair')+
  entry('云端空间','登录 Spark Cloud','打开云端私人空间，浏览公共订阅和广场。','login')+
  '<br><small>本机使用无需账号。连接服务前，可先查看数据范围。</small>'+action('浏览示例资料',"mac('home')",'inline')+'</section></div>'
 }
 const context=()=>section('存储位置')+record('<b>'+name()+'</b><br><small>'+types[mode][3]+'<br>'+status()+'</small>')+link('管理资料来源','sources','切换')+link('连接与同步','sync','设置')+link('任务中心','jobs','任务')
 function profile(){
  return work('我的',
  section('资料与设备')+entry('侧栏','Spark Team',serverEnabled?'工作室 Mac mini · '+(offline?'离线':'在线'):'连接自己的设备',serverEnabled?'team':'pair')+entry('切换','管理资料来源','本机、Spark Team 和云端共同显示在书架','sources')+(cloudEnabled?entry('书架','云端私人工作台','会议、录音、报告和私人订阅','desk'):'')+
  entry('书架',name(),types[mode][3],'storage',status())+
  entry('切换','连接与同步',cloud()?'账号会话、离线缓存':'设备、Spark Team 与公共订阅','sync')+
  entry('今天','订阅管理','私人来源和公共关注分开管理','subscriptions')+
  entry('任务','任务中心','收录、转写、下载和复盘','jobs')+
  section('偏好')+entry('spark','助手与模型',userName()+'　·　'+model,'model')+
  entry('设置','阅读与外观','阅读版式、字体、主题色与快捷键','appearance')+
  entry('我的','隐私与数据','保险箱、导出、废纸篓与账号','privacy'),
  section('账号与服务')+intro(cloud()?'青禾 · 已登录云端私人空间':linked?'已关注的公共内容可下载到个人库。':'当前资料由你管理。使用本机资料无需登录云端。')+
  (cloudEnabled&&!cloud()?link('管理云端账号','account','我的'):'')+link(cloud()?'管理云端账号':linked?'公共服务器':'连接公共订阅',cloud()?'account':linked?'publicSettings':'connect','我的')+link('最近操作','history','复盘')+link('查看首次使用','start','今天'))
 }
 function syncPage(){
  return work('连接与同步',
   (!online()?warn((expired?'会话已过期。':'Spark Team 无法连接。')+' 已缓存的文章可继续阅读。该位置暂不可写，其他位置仍可使用。 '+flow(expired?'重新登录':'重试',expired?'login':'retry','accent')):'')+
   section('存储位置')+entry(types[mode][2],name(),types[mode][3],'storage',status())+
   (cloud()?entry('我的','账号与会话','云端私人资料和公共身份','account'):
    entry('切换','设备同步','iPhone · 数据线　上次同步 09:18','devices')+entry('侧栏','Spark Team',mode==='server'?'查看连接与离线缓存':'从其他设备访问这台 Mac','serverSettings'))+
   section('公共内容')+(cloud()?entry('今天','公共订阅','浏览、关注与建议订阅','public'):
   linked?entry('今天','公共服务器','上次检查 09:42 · 每 30 分钟更新','publicSettings',paused?'已暂停':'已连接')+
   (conflict?entry('报告','正文有新版本','原文有本地修改，两个版本均已保留。','conflict','待核对'):'')+
   entry('我的笔记','公共文章划线','整篇替换与人数统计的区别','highlights',highlights?'已启用':'已关闭'):
   entry('收录','连接公共订阅','只下载关注的内容，私人资料留在原处。','connect'))+
   section('最近活动')+entry('任务','查看任务与失败记录','按执行位置查看下载和写入结果','jobs'),
   section('数据如何流动')+intro(cloud()?'在云端私人空间中，资料保存到云端。公开批注和推荐剪藏需要单独确认。':'设备同步与公共订阅各自运行。公共正文从服务器进入个人库，私人资料不会随订阅上传。')+link('隐私与数据','privacy','设置')+link('管理资料来源','sources','切换'))
 }
 function publicPage(square=false){
  if(!linked&&!cloudEnabled)return work('公共内容',intro('先为个人库连接公共订阅。')+flow('查看连接范围','connect'),context())
  return work(square?'广场':'公共订阅',
   '<div class="tabs">'+flow('公共订阅','public',square?'':'on')+flow('广场','square',square?'on':'')+'</div>'+
   (square?section('读者推荐')+intro('公共服务器 · 仅展示公开内容')+row(5)+row(3)+entry('收录','推荐我的剪藏','检查正文、图片与署名','clip'):
   section('我关注的')+(followed?entry('今天','DeepMind Blog','信息　·　今天 09:42','follow','已关注')+row(1):intro('还没有关注来源。'))+
   section('发现来源')+entry('分析','Dwarkesh Podcast','播客　·　每周更新','podcast')+
   (!followed?entry('今天','DeepMind Blog','信息　·　今天 09:42','follow'):'')+
   entry('收录','建议订阅','向管理员建议新的公共来源','suggest')),
   section('我的公共身份')+intro('青禾　·　公共服务器')+intro('关注来源不会公开你的私人笔记。公开批注和剪藏会显示昵称。')+
   link('修改昵称','nickname','我的')+link('连接与同步','sync','切换')+link('已公开内容','published','我的笔记'),'公共服务器')
 }
 function conflictPage(){
  return head('核对两个版本','DeepMind Blog')+intro('当模型开始规划自己的推理过程　·　公共正文有更新，本地文件有修改。')+
  '<div class="compare"><section><div class="kicker">当前文件　·　昨天 21:18</div><p>模型会把一个问题拆成几个可以检验的步骤。<span class="mark">每一步都消耗计算预算。</span></p>'+record('我的批注<br>比较相同预算下的准确率。')+'</section>'+
  '<section><div class="kicker">公共新版　·　今天 09:42</div><p>模型会把一个问题拆成几个可以检验的步骤。<span class="mark">每次验证也要计入计算预算。</span></p>'+warn('1 处划线无法自动定位。原批注保留在当前文件中。')+'</section></div>'+
  '<div class="actions">'+flow('稍后处理','sync','border')+flow('保留两份','both')+'</div>'
 }
 function detailed(){
  switch(view){
   case 'team':return team.overview()
   case 'members':return team.members()
   case 'desk':return work('云端私人工作台',
    intro('这里的资料仅自己可见。发布到公共服务器需要另行确认。')+
    section('我的资料')+entry('收录','从 Mac 导入','只上传所选文件，原件留在本机。','transfer')+
    entry('会议','整理会议','导入会议资料与录音','file')+entry('我的笔记','随手记','新建云端私人笔记','memo')+
    entry('今天','私人订阅','管理个人来源','subscriptions')+
    section('研究与处理')+entry('复盘','继续复盘','查看历史报告或开始新问题','review')+
    entry('任务','云端任务','转写、抓取与报告进度','jobs'),
    section('处理位置')+intro('上传到云端私人空间。调用外部模型前，单独核对发送内容和密钥存储。')+
    link('模型与费用','model','spark')+link('公共订阅','public','今天')+link('广场','square','我的'),'青禾 · 私人')
   case 'migration':return work('检查已有笔记库',
    intro('文稿 / Spark　·　只读检查完成')+section('可以沿用的资料')+
    record('1,286 篇 Markdown　·　83 个附件<br>保留目录层级、划线、批注和报告引用。')+
    section('需要核对')+warn('2 个附件路径已失效。原有引用保持不变，稍后可在任务中心重新定位。')+
    '<div class="actions">'+flow('返回','start','border')+flow('只建立本机索引','openLocal')+'</div>',
    section('不会改写原文')+intro('资料库仍使用原文件夹。首次索引可暂停，当前操作不迁移账号或密钥。')+link('备份与恢复','backup','报告'),'首次打开')
   case 'missing':return work('无法访问笔记库',
    warn('找不到「文稿 / Spark」。文件夹可能移动、外接磁盘未连接，或访问权限已经过期。')+
    section('当前已暂停')+intro('停止索引、写入和同步。保留旧索引和草稿，未把失联的文件记录成删除。')+
    '<div class="stack">'+flow('重新选择原文件夹','scan')+flow('打开其他库','switch','border')+'</div>',
    section('重新连接时')+intro('核对库标识、资料数量和原路径。身份不一致时，按新资料库打开，不复用旧同步记录。'),'访问中断')
   case 'backup':return work('备份与恢复',section('本机备份')+
    intro('备份包括原始文件、附件、批注、阅读位置和报告关联。不含密码、模型密钥或可重建的检索索引。')+
    entry('报告','新建备份','选择个人库之外的保存位置','backupNow')+
    section('可恢复的副本')+entry('复盘','12 月 14 日　20:10','1,273 篇资料 · 81 个附件','restore'),
    section('安全恢复')+intro('先恢复到新的文件夹。检查内容和引用后，再决定是否管理资料来源。')+link('存储与缓存','storage','书架'))
   case 'sync':return syncPage()
   case 'conflict':return conflictPage()
   case 'public':case 'square':return publicPage(view==='square')
   case 'subscriptions':return work('订阅管理',section('私人订阅')+entry('今天','The Decoder','仅个人库可见 · 每日更新','private')+entry('收录','添加私人订阅','新内容进入个人库','addSub')+section('公共来源')+entry('书架','公共订阅','关注、取消关注与建议订阅','public')+entry('我的','广场','浏览推荐或分享剪藏','square'),context())
   case 'jobs':return work('任务中心',section('任务分配')+entry('收录','新建转写任务','选择本机、Spark Team 或云端','dispatch')+team.task()+section('需要处理')+
    (conflict?entry('报告','公共正文更新','保留了本地文件与新版副本','conflict','1 项冲突'):'')+
    (!jobDone?entry('任务','会议录音转写','OCP Global Summit · '+(cloud()?'云端':'Spark Team')+' · 音频未载入','retryJob','失败'):intro('没有需要处理的任务。'))+
    section('已完成')+(ids().includes(0)?entry('今天','简报已生成','今天 10:00 · '+name(),'brief'):'')+entry('复盘','阅读复盘','昨天 18:30 · '+name(),'report'),
    section('后台运行')+intro('关闭面板不影响已提交的任务。离线时，请在原执行位置确认任务状态后再重试。')+link('最近操作','history','复盘'))
   case 'privacy':return work('隐私与数据',section('存储位置')+
    entry('书架','存储与缓存',types[mode][3],'storage')+entry('我的笔记','保险箱','默认锁定 · 不参与搜索和模型处理','vault')+entry('复盘','废纸篓','查看可恢复项目','trash')+
    entry('报告','导出资料','查看导出范围及保存位置','export')+
    section('服务权限')+entry('spark','模型与费用','查看发送范围和密钥存储位置','model')+
    (cloud()?entry('我的','云端账号','退出或申请注销','account'):entry('我的','公共服务',linked?'管理连接与公开内容':'尚未连接',linked?'publicSettings':'connect')),context())
   case 'model':return work('助手与模型',section('复盘')+entry('spark','助手名称','仅改变助手的称呼','rename',userName())+
    entry('分析','处理位置',model,'provider')+entry('设置','模型密钥',cloud()?'按次提供或保存在服务器':'由个人版服务管理','keys')+
    section('每次发送前')+intro('列出处理位置、资料范围、排除项和费用。保险箱始终排除。')+flow('预览一次复盘','ai'),
    section('费用')+intro('模型可能按输入和输出量计费。未取得单价时显示费用未知。')+(cloud()?warn('服务器管理员在技术上可以解密保存在服务器上的密钥。'):'')+link('最近任务','jobs','任务'))
   case 'history':return work('最近操作',section('今天')+entry('复盘','整理资料标签','涉及 3 篇文章，查看修改前后','undo')+entry('我的笔记','公开记录','查看可撤回的公开内容','published'),context())
   case 'account':return work('云端账号',section('青禾')+entry('我的','公共昵称','用于广场和公开的批注','nickname')+entry('报告','导出我的资料','准备 Markdown 压缩包','export')+entry('切换','退出登录','仅结束当前账号的会话','signout')+
    section('账号管理')+entry('设置',closing?'撤销注销申请':'申请注销账号',closing?'处于 30 天等待期':'申请后有 30 天等待期','closing'),context())
   case 'storage':return work('存储与缓存',section(name())+record(types[mode][3]+'<br><small>'+own()+'</small>')+
    (mode==='local'?entry('书架','打开其他文件夹','切换前检查目录和现有资料','folder')+entry('设置','本地索引','用于全文检索，重建不会修改 Markdown 原文。','index'):entry('书架','离线缓存','只保留可离线阅读的副本','cache'))+
    (mode==='local'?entry('复盘','备份与恢复','备份原文和个人状态，恢复到新文件夹。','backup'):'')+entry('报告','导出个人库','查看范围后再保存','export'),context())
   case 'published':return work('已公开内容',(shared?entry('我的笔记','公开批注','每次验证也应该计入预算。','withdraw'):'')+(clipShared?entry('收录',data[5][2],'广场 · 公开剪藏','withdrawClip'):'')+(!shared&&!clipShared?intro('还没有公开内容。'):'')+link('浏览公共订阅','public'),context())
  }
 }
 const pages=['team','members','migration','missing','backup','desk','sync','conflict','public','square','subscriptions','jobs','privacy','model','history','account','storage','published']
 function updateCurrent(){
  if(view&&document.querySelector('#feed .wrap')){document.querySelector('#feed .wrap').innerHTML='<div class="pathline">'+flow(['public','square'].includes(view)?'‹ 书架':'‹ 我的',['public','square'].includes(view)?'library':'mine','')+'</div>'+detailed()}
  const content=document.querySelector('#feed .wrap')
  if(content&&notice)content.insertAdjacentHTML('afterbegin',record(notice))
 }
 go=function(x){if(view==='missing')return mac('scan');variant='A'
  const retained=draft
  view='';notice='';original.go(x)
  if(retained){draft=retained;if(x==='复盘')render()}}
 openDoc=function(i){if(view==='missing')return mac('scan');if(empty)return mac('capture');if(!readable(i))return sheet('资料暂不可用',intro('请检查来源连接。'),'管理来源','sources');original.openDoc(i)}
 mine=profile
 library=function(){return cat?original.library():shelfPage()}
 paper=function(){
  const list=references.get(idx)
  if(!list)return original.paper()
  return '<div class="scroll" id="text"><article class="paper"><small>复盘报告</small><h1>'+data[idx][2]+'</h1><p>'+data[idx][3]+'</p><h2>引用资料</h2>'+cited(list)+'</article></div>'
 }
 info=function(x){const route={'公共订阅':'public','广场':'square','私人订阅':'subscriptions','保险箱':'vault','最近操作':'history','历史对话':'history','定期复盘':'schedule'}
  if(route[x])mac(route[x]);else original.info(x)}
 search=function(){
  if(view==='missing')return mac('scan')
  openCollection()
  document.querySelector('#findAll')?.focus()
 }
 star=(function(originalStar){return function(){if(!writable(locationOf(idx)))return mac('blocked');originalStar()}})(star)
 capture=()=>mac('capture')
 ask=function(side){
  return original.ask(side).replace(scope,picked.size?'已选 '+picked.size+' 篇':'选择资料')+
   (side?'':'<div class="reviewSources"><div class="between"><b>复盘材料</b>'+flow('从书架选择','choose','inline')+'</div>'+
   (picked.size?materialList([...picked])+'<div class="scope"><small>'+scopeText([...picked])+'</small>'+flow('复盘选中资料','ai','inline')+'</div>':intro('可以同时选择本机、Spark Team 和云端的资料。'))+'</div>')
 }
 range=()=>mac('choose')
 send=function(){if(draft.trim())mac('send')}
 prepare=function(x){draft=x;render();mac(picked.size?'ai':'choose')}
 response=reviewAnswer
 review=function(){return original.review().replace('12 月 9 日 — 15 日','全部来源')}
 // 仅在演示资料间建立明确的主题关联。新增资料没有匹配时不占栏。
 const readingLinks=[
  [2,5,'从机房向外看，电网接入周期如何影响选址。','把电网接入时间放回机柜成本的计算中。'],
  [2,7,'对照你记下的单次用电量与全年请求总量。','用机柜功率与运行时间检验这条笔记。'],
  [2,0,'从芯片效率到供电容量，回顾三个变化。','沿着简报里的供电问题，深入看一场会议。'],
  [5,0,'把电网瓶颈与芯片效率放在一起看。','进一步了解电网接入和选址。'],
  [7,9,'对照上次复盘，重新检查原来的判断。','回看自己对单次耗电和总需求的区分。'],
  [9,2,'从会议原文核对机房用电的计算方式。','辨析单位成本下降和总耗电的关系。'],
  [1,3,'对照蒸馏研究，看模型如何学会分步推理。','了解推理阶段如何分配计算预算。'],
  [3,6,'另一种提高训练效率的思路是改善样本质量。','比较样本质量与教师推理过程的作用。'],
  [5,8,'回看本周复盘里关于基础设施的笔记。','查看电网接入对机房选址的影响。'],
  [8,0,'回看这周简报中的基础设施变化。','从一周的阅读记录中回看这个问题。']
 ]
 const layoutEditor=createReadingLayout({
  sample:()=>original.paper(2),
  stream:()=>ids().filter(i=>page!=='今天'||i===idx||i<7||i>=seed.length).map(i=>row(i,true)).join(''),
  related:addRelated
 })
 fontSizeMenu=()=>layoutEditor.open()
 function relatedItems(){
  const allowed=new Set(ids())
  return readingLinks.flatMap(([a,b,forward,reverse])=>{
   const other=idx===a?b:idx===b?a:null
   if(other===null||other===idx||!allowed.has(other)||references.get(idx)?.includes(other))return []
   return [[other,idx===a?forward:reverse]]
  }).slice(0,3)
 }
 function laterButton(i){
  const text=later.has(i)?'从稍后再读移除':'加入稍后再读'
  return '<button class="saveRelated" aria-pressed="'+later.has(i)+'" title="'+text+'" aria-label="'+text+' · '+esc(data[i][2])+'" onclick="saveRelated('+i+',this)">'+icon('稍后再读',17)+'</button>'
 }
 window.saveRelated=(i,button)=>{
  if(!ids().includes(i))return
  later.has(i)?later.delete(i):later.add(i)
  const parent=button.parentElement
  button.outerHTML=laterButton(i)
  parent.querySelector('.saveRelated').focus({preventScroll:true})
 }
 window.toggleRelated=()=>{
  layoutEditor.toggleRelated()
  app.querySelector('#relatedToggle')?.focus({preventScroll:true})
 }
 function addRelated(article,showRelated){
  if(idx===0||focusMode||panel||app.querySelector('.stream'))return
  const items=relatedItems()
  if(!items.length)return
  const label=showRelated?'收起相关阅读':'显示相关阅读'
  app.querySelector('.bar .space').insertAdjacentHTML('afterend','<button id="relatedToggle" title="'+label+'" aria-label="'+label+'" aria-expanded="'+showRelated+'" onclick="toggleRelated()">'+icon('切换')+'</button>')
  if(!showRelated)return
  const links=items.map(([i,why])=>'<div class="relatedEntry"><button class="relatedLink" onclick="openDoc('+i+')"><small>'+kindOf(i)+'　·　'+esc(data[i][1])+'</small><strong>'+esc(data[i][2])+'</strong><span>'+why+'</span></button>'+laterButton(i)+'</div>').join('')
  const spread=document.createElement('div')
  spread.className='readingSpread'
  article.before(spread)
  spread.append(article)
  spread.insertAdjacentHTML('beforeend','<section class="relatedReading" aria-label="相关阅读"><div class="between"><h2>相关阅读</h2><button aria-label="收起相关阅读" title="收起相关阅读" onclick="toggleRelated()">'+icon('关闭',16)+'</button></div>'+links+'</section>')
 }
 render=function(y){
  const previousOffset=document.querySelector('#text')?.scrollTop
  layoutEditor.beforeRender()
  original.render(y)
  const bar=app.querySelector('.bar')
  const meta=bar.querySelector('.meta')
  meta.outerHTML=action('<span>全部资料</span>',"mac('library')",'location','书架')
  if(!reader&&!document.querySelector('#text'))bar.querySelector('.space').insertAdjacentHTML('afterend',flow(!serverEnabled&&!cloudEnabled?'仅本机':status(),expired?'login':conflict?'conflict':'sources','service '+(!online()||conflict?'attention':'')))
  app.querySelectorAll('aside .mini').forEach((x,j)=>{if(!ids().includes([1,2,4][j]))x.style.display='none'})
  if(document.querySelector('#shelfRows'))app.querySelectorAll('aside .mini').forEach(x=>x.style.display='none')
  if(![...app.querySelectorAll('aside .mini')].some(x=>x.style.display!=='none'))app.querySelectorAll('aside .cap')[1]?.setAttribute('hidden','')
  if(!view&&!reader&&(page==='今天'||page==='复盘'||cat)){
   app.querySelectorAll('.row[onclick^="openDoc("]').forEach(el=>{
    const i=Number(el.getAttribute('onclick').match(/\d+/)[0])
    if(!ids().includes(i)){el.remove();return}
    const label=el.querySelector('small')
    if(label&&!el.classList.contains('articleRow')&&!writable(locationOf(i)))label.insertAdjacentHTML('beforeend','　·　离线副本')
   })
  }
  if(empty&&!view&&page!=='我的'&&!reader){
   app.querySelector('#feed .wrap').innerHTML=head(page,name())+'<div class="empty">'+icon('书架',38)+section('这里还没有资料')+intro('从一篇文章开始，或添加第一个订阅。')+flow('收录资料','capture')+' '+flow('添加订阅','addSub','border')+'</div>'
   app.querySelectorAll('aside .mini').forEach(x=>x.hidden=true)
  }
  const paper=app.querySelector('.paper')
  if(paper){
   const isPublic=(cloudEnabled||linked)&&idx===1
   paper.insertAdjacentHTML('afterbegin','<div class="articleOrigin"><small>'+(isPublic?originText(idx)+' · 公共来源 · 笔记默认私有':own())+'</small>'+pickButton(idx)+(team.teamMode&&team.group(idx)==='mine'&&locationOf(idx)==='server'?flow('共享权限','access','inline'):'')+(isPublic?flow(idx===1?'公开批注':'推荐到广场',idx===1?'share':'clip','inline'):'')+'</div>')
   layoutEditor.mount()
   const scroll=document.querySelector('#text')
   if(y!=null||previousOffset!=null)scroll.scrollTo({top:y??previousOffset,behavior:'instant'})
  }else updateCurrent()
 }
 function command(id){
  if(view==='missing'&&!['scan','switch','sources','start','cloud','local','server','pair','login','paired','logged','openLocal','folder','missing'].includes(id))return sheet('资料库已暂停',intro('重新授权之前无法写入。'),'重新选择文件夹','scan')
  if(expired&&['desk','public','square','published'].includes(id))return mac('blocked')
  if(['guest','member0'].includes(id)&&view!=='members')mac('members')
  if(team.handle(id))return
  if(id==='solo'||id==='serverSettings')id='team'
  if(id==='account'||id==='desk')mode='cloud'
  if(pages.includes(id)){
   variant='A'
   view=id;page=['public','square'].includes(id)?'书架':'我的';reader=false;panel='';cat='';focusMode=false;historyStack=[];pos=0;notice='';render();return
  }
  const done=t=>{modal.close();notice=t;render()}
  const choice=k=>entry(types[k][2],locations[k],types[k][3],k,!available(k)?'添加':(writable(k)?'':'缓存 ')+ids().filter(i=>locationOf(i)===k).length+' 篇')
  const sample=t=>record('示例 · '+t)
  if(!online()&&['share','clip','post','recommend','export','connect','newSub','retryJob','publicSettings','closing','follow','publish','transfer','withdraw','withdrawClip','public','square','subscribe','addSub','suggest','syncNow','keys','highlights','signout','devices','undo'].includes(id))return mac('blocked')
  switch(id){
  case 'start':modal.close();view='';welcome();break
  case 'switch':case 'sources':sheet('资料来源',intro('同一份资料只出现一次。选择位置可以筛选书架，原文件保持在原处。')+choice('local')+choice('server')+choice('cloud')+link('查看全部资料','library','书架')+link('连接与同步','sync','设置'));break
  case 'local':case 'server':case 'cloud':
   if(!available(id))return mac(id==='cloud'?'login':'pair')
   openCollection(id);break
  case 'filters':showFilters();break
  case 'applyFilters':
   audience=document.querySelector('#byOwner').value;place=document.querySelector('#byLocation').value
   modal.close();refreshShelf();break
  case 'clearFilters':audience=place='all';modal.close();refreshShelf();break
  case 'categories':sheet('资料分类',groups.map(k=>action(k,"browseKind('"+k+"')",'full','书架')).join(''));break
  case 'choose':openCollection();break
  case 'compose':go('复盘');break
  case 'folder':sheet('本机笔记库',intro('选择 Mac 上的文件夹。首次打开先检查内容，确认后才建立索引。')+entry('书架','选择已有文件夹','读取现有资料，保持目录结构。','scan')+entry('复盘','检查旧版 Spark 资料','预览兼容性与异常引用。','migration')+entry('收录','新建空库','在文稿中创建新的笔记库。','new'));break
  case 'backupNow':sheet('选择备份位置',sample('外置磁盘 / Spark 备份')+intro('写入副本后校验文件。不会覆盖上次备份。'),'创建示例备份','simulate');break
  case 'restore':sheet('恢复到新文件夹',sample('文稿 / Spark 恢复副本')+intro('保留个人库，先在恢复副本中检查笔记和引用。'),'恢复示例副本','simulate');break
  case 'scan':sheet('确认打开',sample('文稿 / Spark<br>1,286 篇 Markdown　·　83 个附件')+intro('在这台 Mac 建立检索索引。保留原文件与批注，不上传资料。'),'打开资料库','openLocal');break
  case 'new':sheet('新建本机笔记库',sample('文稿 / 新笔记库')+intro('仅在本机创建。稍后可以连接服务。'),'创建空库','empty');break
  case 'openLocal':case 'empty':view='';empty=fresh=id==='empty';if(empty){picked.clear();serverEnabled=cloudEnabled=false}openCollection();break
  case 'pair':sheet('连接 Spark Team',intro('选择局域网内已发现的设备，核对配对码后授权。')+sample('Mac mini　·　Spark Team<br>配对码　<strong>318 204</strong>')+intro('资料保存在这台服务器。此 Mac 只缓存已打开的内容。'),'配对并打开','paired');break
  case 'paired':serverEnabled=true;offline=false;empty=false;openCollection();break
  case 'login':sheet('登录 Spark Cloud',intro('把云端私人资料加入书架。本机文件不会自动上传。')+sample('示例账号　·　青禾<br>正式版使用服务器登录页验证身份。')+intro('本原型不接收密码，不连接服务。'),'使用示例账号','logged');break
  case 'logged':cloudEnabled=true;expired=false;empty=false;openCollection();break
  case 'search':search();break
  case 'split':layoutEditor.forceSplit();openDoc(2);break
  case 'typeset':case 'fonts':openDoc(2);layoutEditor.open(id==='fonts');break
  case 'article':case 'assistant':case 'notes':openDoc(2);if(id!=='article')toggle(id==='notes'?'笔记':'助手');break
  case 'library':openCollection();break
  case 'home':case 'mine':case 'review':go(({home:'今天',library:'书架',mine:'我的',review:'复盘'})[id]);break
  case 'connect':sheet('连接公共订阅',intro('在「'+name()+'」里阅读关注的公共内容。')+sample('公共服务器　·　青禾')+
   record('下载到个人库　　关注的正文和图片<br>保留在原处　　　私人订阅、会议、论文和复盘')+
   intro('公共文章划线默认不发送。公开批注、推荐剪藏均需逐项确认。'),'连接并选择来源','connected');break
  case 'connected':linked=true;followed=false;mac('public');break
  case 'publicSettings':sheet('公共服务器',intro('青禾　·　只下载已关注来源。断开后保留已下载文件。')+
   entry('今天','公共订阅','查看关注与发现来源','public')+entry('我的笔记','公共文章划线','整篇替换与人数统计','highlights')+
   link(paused?'恢复自动更新':'暂停自动更新','pause','设置')+link('立即检查更新','syncNow','切换')+link('断开连接','disconnect','关闭'));break
  case 'pause':paused=!paused;mac('sync');break
  case 'syncNow':done('已检查关注的来源。没有其他更新。');break
  case 'disconnect':sheet('断开公共服务器？',intro('保留已下载的正文和笔记。停止更新与划线发送。已公开的内容仍在服务器上，请在断开前单独撤回。')+link('查看已公开内容','published'),'断开并保留文件','disconnected','danger border');break
  case 'disconnected':linked=false;highlights=false;paused=false;mac('sync');break
  case 'highlights':sheet('公共文章划线',warn('开启后，个人库会逐篇替换这个账号在公共文章上的云端划线。其他设备的划线可能被覆盖。')+
   intro('会发送划线原文和定位所需的上下文。关闭人数统计仍可能保存划线。停止发送不会删除已上传内容。'),
   highlights?'停止发送':'允许整篇替换','toggleHighlights');break
  case 'toggleHighlights':highlights=!highlights;mac('sync');break
  case 'both':conflict=false;mac('sync');done('原文件保持不变。新版另存为「公共新版」，待手动核对批注。');break
  case 'devices':sheet('设备同步',sample('iPhone　·　已连接<br>手机 → 个人库　2 条批注<br>个人库 → 手机　6 篇文章')+intro('仅在两台设备间传输这些变更。冲突项目单独处理。'),'同步 8 项','synced');break
  case 'synced':done('示例同步完成，已核对 8 项。');break
  case 'retry':offline=false;done('已恢复连接。');break
  case 'blocked':sheet(empty?'资料库为空':'当前无法提交',intro(empty?'请先添加资料。':'已保留当前内容。连接恢复后，请核对目标，再决定是否提交。'),empty?'收录资料':expired?'重新登录':'重试连接',empty?'capture':expired?'login':'retry');break
  case 'share':case 'clip':{
   const clip=id==='clip'
   sheet(clip?'推荐剪藏到广场':'公开一条批注',intro('青禾　·　公共服务器上的读者可见')+
   record(clip?data[5][2]+'<br>正文及 2 张图片，不含私人备注。':'DeepMind Blog<br>“每次验证也应该计入预算。”')+intro('仅发送上面列出的内容。可在已公开内容中撤回。'),
   clip?'确认推荐':'确认公开',clip?'recommend':'post');break}
  case 'post':case 'recommend':if(id==='post')shared=true;else clipShared=true;mac('published');break
  case 'withdraw':case 'withdrawClip':sheet('撤回公开内容？',intro('撤回后保留自己的原件。'),'确认撤回',id==='withdraw'?'unpost':'unclip');break
  case 'unpost':case 'unclip':if(id==='unpost')shared=false;else clipShared=false;mac('published');break
  case 'follow':sheet('DeepMind Blog',intro(followed?'取消关注后，已下载的文章与笔记仍然保留。':cloud()?'加入云端关注。':'新增正文和图片会下载到个人库。'),followed?'取消关注':'关注来源','subscribe');break
  case 'subscribe':followed=!followed;mac('public');break
  case 'capture':destination='local';connectionTarget='';sheet('收录资料',intro('下一步选择保存位置。')+entry('收录','网页剪藏','保留正文、原始网址与图片','clipIn')+entry('我的笔记','随手记','新建一条私人笔记','memo')+entry('报告','导入文件','论文、会议资料或录音','file')+entry('今天','订阅来源','持续接收更新','addSub'));break
  case 'clipIn':case 'memo':case 'file':case 'transfer':{
   if(connectionTarget!==id)destination=(id==='transfer'||view==='desk')&&writable('cloud')?'cloud':'local'
   connectionTarget=id
   sheet(id==='transfer'?'复制到云端私人空间':'确认收录',sample(({clipIn:'网页剪藏 · 电网会成为新的瓶颈吗？',memo:'随手记 · 对照算力成本与总需求',file:'会议记录 · 附件 1 个',transfer:'从本机选取的论文 · 1 个 PDF'})[id])+
    targetPicker(),destination==='local'?'保存到本机':'确认上传','captured');break}
  case 'captured':{
   if(empty)empty=false
   const kind=({clipIn:'剪藏',memo:'随手记',file:'会议',transfer:'论文'})[connectionTarget]
   const title=({clipIn:seed[5][2],memo:'对照算力成本与总需求',file:'会议记录',transfer:'从本机选取的论文'})[connectionTarget]
   origin[data.length]=destination;data.push([kind,'我的收录',title,'已保存到'+locations[destination], '新','刚刚'])
   openCollection();break}
  case 'ai':case 'send':confirmScope(id);break
  case 'runReview':
   if(pending.some(i=>!readable(i)||!team.canUse(i)))return confirmScope(operation)
   evidence=pending.slice()
   promptText=draft;draft='';reply='yes'
   reportText=evidence.length===3&&[2,5,7].every(i=>evidence.includes(i))?
    '单次推理更省电，不代表总用电会下降。机柜供电和电网接入决定扩张速度，还要对照请求总量的变化。':
    '这次选择了 '+evidence.length+' 篇材料。以下为可回看的原文，示例未调用真实模型。'
   render();break
  case 'saveReview':
   if(connectionTarget!=='saveReview')destination='local'
   connectionTarget='saveReview';sheet('保存复盘报告',intro('包含复盘正文与 '+evidence.length+' 条引用，不复制来源文件。')+targetPicker(),destination==='local'?'保存到本机':'确认上传','savedReview');break
  case 'savedReview':{
   const i=data.length
   origin[i]=destination;references.set(i,evidence.slice())
   data.push(['报告','阅读复盘','阅读复盘 · '+evidence.length+' 篇资料',reportText,'研','刚刚'])
   saved.unshift(i);openCollection();break}
  case 'provider':sheet('处理位置',intro('复盘时仍可单独选择处理位置。')+entry('侧栏','本机模型','需要本机已安装模型','onDevice')+entry('spark','云端模型','每次发送前确认资料范围','remote'));break
  case 'onDevice':case 'remote':model=id==='remote'?'云端模型':'本机模型';mac('model');break
  case 'keys':sheet('模型密钥',cloud()?warn('服务器管理员在技术上可以解密服务器保存的密钥。建议优先使用单次授权。'):intro('由个人版服务读取密钥。原型不保存任何凭据。')+intro('可移除授权，已产生的费用不会撤销。'));break
  case 'appearance':sheet('阅读与外观',intro('主题色')+'<div class="swatches">'+['blue','green'].map(k=>action('<i style="background:'+SparkDesign[k==='blue'?'light':'green'].signal+'"></i>'+(k==='blue'?'强调蓝':'绿色'),"setTheme('"+k+"');mac('appearance')",document.body.dataset.theme===k?'on':'border')).join('')+'</div>'+record('浅色背景　云舞白<br><small>主题色用于选中状态、操作和品牌标识。</small>')+link('阅读版式 · 实时预览','font','我的笔记')+action('切换浅深色',"document.body.classList.toggle('dark')",'full','设置')+intro('⌘K 搜索　　⌘J 助手　　⌘, 设置　　Esc 返回'));break
  case 'font':layoutEditor.open(false,true);break
  case 'rename':rename();break
  case 'brief':case 'report':openDoc(id==='brief'?0:8);break
  case 'export':sheet('导出「'+name()+'」',intro('导出为 Markdown 压缩包。保存前选择本机位置。')+sample('正文、笔记与附件　·　不含账号凭据')+(cloud()?intro('由云端生成压缩包，完成后下载到这台 Mac。'):''),'准备导出','exported');break
  case 'exported':sheet('示例导出已准备好',intro('正式版在这里选择保存位置。本次没有写入磁盘。'));break
  case 'closing':sheet(closing?'撤销注销申请？':'申请注销云端账号？',warn('申请后有 30 天等待期。到期清除私人数据，无法恢复。建议先导出。')+link('先导出资料','export'),closing?'撤销申请':'提交示例申请','closeAccount','danger border');break
  case 'closeAccount':closing=!closing;mac('account');break
  case 'signout':sheet('退出当前账号？',intro('停止访问云端私人空间。本机个人库仍可打开。'),'退出','logout');break
  case 'logout':cloudEnabled=false;mode='local';evidence=[];draft='';promptText='';reply='';picked.forEach(i=>{if(!readable(i))picked.delete(i)});openCollection();break
  case 'retryJob':sheet('重试转写',intro('请先重新指定音频文件。示例中使用原会议录音。'),'重新载入并重试','jobFinished');break
  case 'jobFinished':jobDone=true;mac('jobs');break
  case 'briefing':go('今天');break
  default:{
   const item={
    vault:['保险箱已锁定','解锁需要系统验证。保险箱不进入搜索、自动同步与模型范围。'],
    trash:['废纸篓','没有可以恢复的资料。'],
    cache:['离线缓存','已缓存 12 篇文章。清除缓存之前，先核对未发送的改动。'],
    index:['重建索引','重建期间可继续阅读。原始 Markdown 保持不变。'],
    schedule:['定期复盘','默认关闭。启用前展示执行时间、模型、范围与费用。'],
    undo:['撤销标签整理','将为 3 篇文章恢复之前的标签，执行前重新核对文件。'],
    nickname:['公共昵称','青禾　·　公开批注和广场推荐使用此名称。'],
    suggest:['建议订阅','向公共服务器管理员提交来源名称和网址。确认后对方可以看到这条建议。'],
    podcast:['Dwarkesh Podcast','公共播客 · 关注后接收新节目。'],
    private:['The Decoder','私人订阅，仅个人库可见。'],
    addSub:['添加私人订阅','示例来源 · The Decoder。新增文章保存到个人库。']
   }[id]
   if(!item)throw Error(id)
   sheet(item[0],intro(item[1]),['suggest','addSub','podcast','index','undo'].includes(id)?'确认演示':'','simulate')
  }}
 }
 window.browseKind=k=>{openCollection();shelfKind(k)}
 window.mac=id=>id==='simulate'?sheet('已完成示例操作',intro('没有发出请求或修改真实资料。')):command(id)
 document.addEventListener('keydown',e=>{
  if(layoutEditor.active())return
  if(app.querySelector('.start')){if(e.metaKey&&['j','k',','].includes(e.key))e.stopImmediatePropagation();return}
  if(e.metaKey&&e.key===','){e.preventDefault();mac('mine')}
  if(e.key==='Escape'&&!modal.open&&view&&!reader)mac(['public','square'].includes(view)?'library':'mine')
 },true)
 render()
 if(['review','ai','joint','answer'].includes(scenario)) [2,5,7].forEach(i=>picked.add(i))
 if(scenario==='filters'){openCollection();showFilters()}
 else if(scenario==='meetingShelf'){openCollection();shelfKind('会议')}
 else if(scenario==='shared'){openCollection();shelfAudience('shared')}
 else if(scenario==='access'){openDoc(2);mac('access')}
 else if(scenario==='permission'){openDoc(9);mac('ai')}
 else if(scenario==='limited'){picked.add(4);picked.add(5);go('复盘');mac('ai')}
 else if(scenario==='localOnly'){serverEnabled=cloudEnabled=false;openCollection()}
 else if(['linked','home','briefRead','quiet'].includes(scenario))mac('home')
 else if(scenario==='switch'||scenario==='joint'){openCollection()}
 else if(scenario==='search')openCollection('all','电力')
 else if(scenario==='server'||scenario==='cloud')openCollection(scenario)
 else if(scenario==='answer'){go('复盘');pending=[...picked];draft='推理更便宜，用电量就会下降吗？';mac('runReview')}
 else if(['offline','session'].includes(scenario))mac('sync')
 else if(scenario==='share'){openDoc(1);mac('share')}
 else if(scenario==='ai'){model='云端模型';go('复盘');mac('ai')}
 else if(scenario==='private'){mac('subscriptions');mac('private')}
 else mac(scenario)
}
