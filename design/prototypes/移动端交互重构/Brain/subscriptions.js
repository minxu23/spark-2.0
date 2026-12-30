'use strict';
// 演示数据只有收录方式和订阅状态两套独立记录。取消订阅不操作书架。
const feedFixtures=[
 ['播客','科学早班车','刚刚','在轨道上测量地球的温度','遥感团队比较了地面数据和卫星观测。','测量起点不一样，误差就很难消除。'],
 ['播客','设计慢谈','刚刚','当界面学会留白','两位设计师回望一次信息架构改版。','第一步是把重复的入口放在一起。'],
 ['信息','产品手记','刚刚','验证一个小需求要走多远','从用户反馈到第一次试用。','先把假设缩小到一个可以观察的行为。'],
 ['信息','算力周刊','刚刚','推理任务里的空闲时间','对比三类负载在一天中的峰谷。','吞吐率会受到排队方式的影响。'],
 ['信息','开源速递','刚刚','小团队的开源维护成本','把每一项维护任务都计入时间。','维护者在故障响应之外也要评估沟通开销。']
];
function extraSource(i){
 const x={42:['science','前沿科技'],43:['design','产品设计'],45:['compute','算力芯片'],46:['open','工程开发']}[i];
 if(!x)return null;
 const [kind,name]=feedFixtures[i-42];return {kind,name,key:kind+'-'+x[0],topic:x[1]}
}
const podScopes={all:'全部收录',following:'已订阅',unfollowed:'未订阅',single:'单集收录',playlist:'零星学习'};
const podMember=(s,i,scope=s.podScope)=>{
 if(scope==='single')return s.standalone.has(i);
 if(scope==='playlist')return fromPlaylist(i);
 if(scope==='all')return true;
 return s.subscriptions.has(sourceMeta(i)?.key)===(scope==='following')
};
const isFollowing=i=>state.subscriptions.has(sourceMeta(i)?.key);
function registerSource(s,i){
 const m=sourceMeta(i);if(!m||s.subscriptions.has(m.key))return false;
 s.subscriptions.set(m.key,{...m,anchor:i,paused:false,auto:false});
 return true
}
function subscriptionSeed(s,empty){
 s.subscriptions=new Map();s.podScope='all';s.standalone=new Set(empty?[]:seededSingles);
 s.subsUI={kind:'播客',pane:'active',topic:'',term:'',checked:false};
 s.refreshLog=new Set();s.stopped=new Set();s.lastAnchor=new Map();
 if(!empty){
  for(const i of [0,6,42,1,45])registerSource(s,i);
  const libraryProgram=s.docs.find(i=>fixtureEpisodes.get(i)?.slot===0);
  if(libraryProgram){registerSource(s,libraryProgram);s.subscriptions.get(sourceMeta(libraryProgram).key).paused=true}
  s.pending.push(44)
 }
}
function manageList(s){
 const rows=new Map([...s.subscriptions].map(([k,r])=>[k,{...r,count:0,pending:0}]));
 for(const i of s.docs){
  const meta=sourceMeta(i);if(!meta)continue;
  const row=rows.get(meta.key);if(row){row.count++;row.first??=i}
 }
 for(const i of s.pending){const row=rows.get(sourceMeta(i)?.key);if(row)row.pending++}
 return [...rows.values()]
}
const subUnit=kind=>kind==='播客'?'期':'篇';
const subObject=kind=>kind==='播客'?'节目':'来源';
function subscriptionRows(ignoreTopic=false){
 const {term,pane,topic,kind}=state.subsUI,words=splitTerms(term);
 return manageList(state).filter(r=>r.kind===kind&&(!topic||ignoreTopic||topic===r.topic)&&
  (pane==='active'||(pane==='paused'?r.paused:!r.count))&&words.every(w=>(r.name+' '+r.topic).toLowerCase().includes(w)))
}
function subscriptionStats(){
 const rows=manageList(state).filter(x=>x.kind===state.subsUI.kind);
 return {active:rows.length,paused:rows.filter(x=>x.paused).length,pending:rows.reduce((n,r)=>n+r.pending,0),empty:rows.filter(x=>!x.count).length}
}
function resetSubUI(kind=state.subsUI.kind){
 Object.assign(state.subsUI,{kind,pane:'active',topic:'',term:'',checked:state.refreshLog.has(kind)})
}
function subCount(){
 const n=state.subscriptions.size;
 return n?n+' 个来源':'添加来源'
}
function subKindBar(){
 const u=state.subsUI;
 return '<div class="subKind">'+['播客','信息'].map(kind=>B('subKind:'+kind,kind,'modeChoice','','aria-pressed="'+(u.kind===kind)+'"')).join('')+'</div>'
}
function subTopics(){
 const rows=subscriptionRows(true),u=state.subsUI;
 const topics=[...new Set([...rows.map(r=>r.topic),u.topic])].filter(Boolean);
 return '<div class="topicList">'+['',...topics].map(t=>{
  const n=t?rows.filter(r=>r.topic===t).length:rows.length,chosen=u.topic===t;
  return B('subTopic:'+(t||'all'),'<span class="grow">'+(t||'全部分类')+'</span><span class="meta">'+n+' 个来源</span><span class="chosenMark">'+(chosen?ic('check',16):'')+'</span>','row','','aria-pressed="'+chosen+'"')
 }).join('')+'</div>'
}
function podChoices(){
 const ids=matchingDocs({...state.scope,topic:'',source:''},state.term,false,'all');
 return '<div class="podChoices">'+Object.entries(podScopes).map(([key,name])=>{
  const hits=ids.filter(id=>podMember(state,id,key)),on=state.podScope===key;
  const qty=grouped()&&!['single','playlist'].includes(key)?digits(new Set(hits.map(id=>sourceMeta(id).key)).size)+' 档':digits(hits.length)+' 期';
  const caption={single:'通过链接单独收录，订阅后仍保留',playlist:'来自播放列表「零星学习」',following:'含暂停更新的节目',unfollowed:'含已取消订阅的节目'}[key];
  return B('podScope:'+key,'<span class="grow">'+name+(caption?'<small>'+caption+'</small>':'')+'</span><span class="meta">'+qty+'</span><span class="chosenMark">'+(on?ic('check',15):'')+'</span>','row','','aria-pressed="'+on+'"')
 }).join('')+'</div>'
}
function podBar(){
 const mode=(key,title)=>B('catalogView:'+key,title,'modeChoice','','aria-pressed="'+(state.views.播客===key)+'"');
 const label=podScopes[state.podScope],scope=state.scope.topic;
 return '<div class="between catalogSwitch podBar"><div class="h" role="group" aria-label="播客浏览方式">'+mode('groups','按节目')+mode('docs','按单集')+'</div>'+
 B('podFilter',label+ic('down',15),'topicChoice'+(state.podScope==='all'?'':' active'),'筛选播客，当前'+label)+'</div>'+
 (scope?'<div class="podApplied">'+B('topicMenu',esc(scopeLabel())+ic('down',14),'link')+link('podReset','清除分类')+'</div>':'')
}
function subProgramTools(i){
 const meta=sourceMeta(i),r=state.subscriptions.get(meta.key);
 const note=r?(r.paused?'更新已暂停':'已订阅'):state.stopped.has(meta.key)?'已取消订阅':'未订阅';
 const about=episodeMeta(i)?.about;
 return '<div class="programLine"><span>'+note+(about?'　'+esc(about):'')+'</span>'+
 (r?link('subDetail:'+meta.key,'管理订阅'):link('oneJoin:'+i,state.stopped.has(meta.key)?'重新订阅':'订阅'+subObject(meta.kind)))+'</div>'
}
function describeSource(key){
 const r=manageList(state).find(x=>x.key===key);
 if(!r)return blank('已取消订阅','保留全部已收录资料。','back','返回');
 const unit=subUnit(r.kind);
 return '<div class="sourceSettings"><h1>'+esc(r.name)+'</h1><p class="note">'+esc(r.topic)+' · '+(r.paused?'已暂停更新':r.auto?'自动检查更新':'手动检查更新')+'</p>'+
 group((r.count?row('subShelf:'+key,'shelf','书架已收录',r.count+' '+unit):statusRow('书架已收录','0 '+unit))+
 (r.pending?row('subQueue:'+key,'clock','待选',r.pending+' '+unit):statusRow('待选','暂无')))+
 (r.count?'':'<p class="note">首次收录后，书架会显示这个来源。</p>')+
 section('更新')+group((r.paused?'':row('subRefresh:'+key,'sync','立即刷新',state.refreshLog.has(key)?'刚刚刷新':'',false)+B('subAuto:'+key,'<span class="grow">自动检查更新</span><span class="meta">'+(r.auto?'已开启':'已关闭')+'</span>','row','','role="switch" aria-checked="'+r.auto+'"'))+
 row('subPause:'+key,'',r.paused?'恢复更新':'暂停更新','',false))+
 '<p class="note">更新只检查新内容，选好后再收录。'+(r.paused?'暂停期间保留待选内容。':'')+'</p>'+B('subStop:'+key,'取消订阅','link subStop')+'</div>'
}
function subscriptionImport(){
 const ids=state.subsUI.kind==='播客'?[0,6,43]:[1,45,46],fresh=ids.filter(i=>!isFollowing(i));
 return '<p class="note">核对示例订阅清单。已有来源会自动跳过，暂停设置保持不变。</p>'+group(ids.map(i=>statusRow(esc(doc(i)[1]),isFollowing(i)?'已订阅':'可添加')).join(''))+
  (fresh.length?B('demoImport','添加 '+fresh.length+' 个来源','btn primary full'):link('back','返回订阅管理'))
}
const exampleFeedURL=i=>'https://example.org/'+(i===43?'design-talk':'open-news')+'/feed.xml';
function subscriptionPanel(){
 const s=state,u=s.subsUI;
 if(s.sheet==='podFilter')return ['收录范围',podChoices()+group(row('topicMenu','filter','按分类筛选',esc(scopeLabel()))+row('oneAdd','add','收录播客单集'))];
 if(s.sheet==='subStop'){
  const r=s.subscriptions.get(s.stopKey);if(!r)return null;
  const n=s.docs.filter(i=>sourceMeta(i)?.key===r.key).length;
  return ['取消订阅「'+r.name+'」？','<p class="note">停止检查更新，移除该来源的待选内容。'+(n?'书架里的 '+n+' '+subUnit(r.kind)+'资料及其星标、笔记和阅读进度都会保留。':'随时可以重新订阅。')+'</p>'+B('subConfirmStop','确认取消订阅','btn full subStop')+link('dismiss','继续订阅')]
 }
 if(s.sheet==='subAdd'){
  const roots=u.kind==='播客'?[43,42,0,6,22]:[46,45,1];
  const stopped=[...s.stopped].map(k=>s.lastAnchor?.get(k)).filter(i=>i!=null&&categoryOf(i)===u.kind);
  const choices=[...new Map([...stopped,...roots].map(id=>[sourceMeta(id).key,id])).values()];
  return ['添加'+u.kind+'订阅','<label class="oneField">订阅链接<input id="feedURL" type="url" value="'+esc(s.feedURL||'')+'" placeholder="粘贴 RSS 或频道链接" autocomplete="off"></label>'+
   (s.urlError?'<p class="oneError" role="alert">离线原型请使用下面的示例来源。</p>':'')+
   '<div class="between">'+link('subPreview:'+roots[0],'使用示例链接')+B('subLink','核对来源','link')+'</div><p class="meta">示例来源</p>'+group(choices.map(i=>row('subPreview:'+i,'',esc(doc(i)[1]),isFollowing(i)?'已订阅':s.stopped.has(sourceMeta(i).key)?'重新订阅':'')).join(''))+link('importPreview','导入订阅清单','next')]
 }
 if(s.sheet==='subPreview'){
  const i=s.subPreview,m=sourceMeta(i),exists=isFollowing(i);
  return [exists?'已经订阅':'确认订阅',oneInfo(m.topic,m.name,episodeMeta(i)?.about||'检查更新后，选择需要收录的内容。历史资料保持原样。')+([43,46].includes(i)?'<p class="note">'+esc(exampleFeedURL(i))+'</p>':'')+
   B(exists?'subDetail:'+m.key:'subAccept',exists?'查看订阅':'确认订阅','btn primary full')+link('subAdd','返回来源列表')]
 }
 return null
}


// 待选由来源 ID 和早先的收录结果共同决定。反复刷新同一批不增加条目。
function refreshFeeds(s,kind,key){
 const ids=new Set(s.pending);
 let checked=0,added=0;
 for(const r of s.subscriptions.values()){
  if(r.kind!==kind||r.paused||key&&r.key!==key)continue;
  s.refreshLog.add(r.key);checked++;
  for(const id of [0,8,9,10,42,43,44,45,46,22,26]){
   if(sourceMeta(id)?.key!==r.key||s.docs.includes(id)||ids.has(id))continue;
   ids.add(id);added++
  }
 }
 if(!key&&checked){s.refreshLog.add(kind);s.subsUI.checked=true}
 s.pending=[...ids];
 return !checked?'没有可刷新的订阅':added?'新增 '+added+' '+subUnit(kind)+'待选':'已检查，没有新增内容'
}
function eligibleQueue(r=current()){
 if(r?.kind!=='queue')return [];
 return state.pending.filter(i=>categoryOf(i)===r.media&&isFollowing(i)&&!state.docs.includes(i)&&r.scopeKeys.includes(sourceMeta(i).key)&&(!r.key||r.key===sourceMeta(i).key))
}
function queueSelection(r=current()){return eligibleQueue({...r,key:''}).filter(id=>r.selected.has(id))}
function sourceRail(){
 const r=current(),queue=r.kind==='queue',kind=queue?r.media:state.subscriptions.get(r.id)?.kind;
 const all=manageList(state).filter(m=>m.kind===kind&&(queue?m.pending&&r.scopeKeys.includes(m.key):!r.choices||r.choices.includes(m.key)));
 const name=queue?'subSlice:':'subSwitch:';
 const entry=(key,title,summary)=>{
  const selected=key===(queue?r.key:r.id);
  return B(name+key,'<span class="grow">'+esc(title)+'</span><span class="meta">'+summary+'</span>','row','','aria-pressed="'+selected+'"')
 };
 return '<div class="topicList">'+(queue?entry('','全部待选',all.reduce((n,row)=>n+row.pending,0)+' '+subUnit(kind)):'')+
 all.map(row=>entry(row.key,row.name,queue?row.pending+' '+subUnit(kind):row.paused?'已暂停':row.pending?'待选 '+row.pending:'')).join('')+'</div>'
}
function queuePage(){
 const r=current(),ids=eligibleQueue(),picked=queueSelection(),n=picked.length;
 const title=r.key?state.subscriptions.get(r.key)?.name:'待选'+r.media;
 const bar='<div class="between"><span class="meta">'+esc(title||'')+' · '+ids.length+' '+subUnit(r.media)+'</span>'+(ids.length?link('subSelectAll',ids.every(i=>r.selected.has(i))?'取消全选':'全选'):'')+'</div>';
 if(!ids.length)return blank('暂无待选内容','新内容会在刷新后显示。','back','返回');
 return bar+ids.map(i=>B('select:'+i,'<span class="center pick '+(r.selected.has(i)?'on':'')+'">'+(r.selected.has(i)?ic('check',15):'')+'</span><span class="grow"><strong>'+esc(doc(i)[3])+'</strong><span class="meta">'+esc(sourceOf(i))+' · '+esc(doc(i)[2])+'</span><span class="queueIntro">'+esc(doc(i)[4])+'</span></span>','queue subQueue','','aria-pressed="'+r.selected.has(i)+'"')).join('')+
 '<div class="queueCommit">'+B('plan','查看收录计划'+(n?' · '+n+' '+subUnit(r.media):''),'btn primary full','',n?'':'disabled')+'</div>'
}
function queuePlan(){
 const r=current(),ids=queueSelection();
 return ['收录计划',ids.map(i=>'<div class="oneInfo"><span>书架 / '+r.media+' / '+esc(sourceOf(i))+'</span><h3>'+esc(doc(i)[3])+'</h3></div>').join('')+
  '<p class="note">只收录所选内容，未选的留在待选列表。本次仅作离线演示。</p>'+B('collect','确认收录 '+ids.length+' '+subUnit(r.media),'btn primary full','',ids.length?'':'disabled')]
}
function subAction(op,v,i){
 const s=state,r=current(),u=s.subsUI;
 const changeView=()=>{s.pos[routeKey()]=0;s.open=false;s.sheet='';s.panel='local'};
 const enter=(kind,extra={})=>{if(r)r.panel=s.panel;push(kind,extra);s.panel='local';s.pos[routeKey()]=0};
 switch(op){
 case 'podFilter':s.sheet=op;break;
 case 'podReset':case 'podScope':{
  const key=op==='podReset'?s.podScope:v;
  if(!inCatalog()||s.cat!=='播客'||!Object.hasOwn(podScopes,key))return true;
  s.podScope=key;s.scope.topic='';s.scope.source='';s.page=1;s.viewMemory={};
  if(op==='podScope'&&(key==='single'||key==='playlist')){s.views.播客='docs';if(s.scope.order==='name')s.scope.order='recent'}
  changeView();break
 }
 case 'subs':
  if(r?.kind==='subs'){s.sheet='';break}
  if(s.tab!=='mine'){gotoTab('mine',true)}
  resetSubUI('播客');enter('subs');break;
 case 'subKind':if(['播客','信息'].includes(v)){resetSubUI(v);changeView()}break;
 case 'subPane':if(['active','paused','empty'].includes(v)){u.pane=v;u.topic='';changeView()}break;
 case 'subTopic':u.topic=v==='all'?'':v;changeView();break;
 case 'subClear':resetSubUI();changeView();break;
 case 'subAdd':s.sheet='subAdd';s.feedURL='';s.urlError=false;break;
 case 'subLink':{
  if(s.sheet!=='subAdd')break;
  s.feedURL=$('#feedURL').value.trim();const id=u.kind==='播客'?43:46;
  if(s.feedURL!==exampleFeedURL(id)){s.urlError=true;break}
  s.subPreview=id;s.sheet='subPreview';break
 }
 case 'subPreview':if(s.sheet==='subAdd'&&[0,6,1,22,42,43,45,46,...(s.lastAnchor?.values()||[])].includes(i)){s.sheet=op;s.subPreview=i}break;
 case 'subAccept':{
  if(s.sheet!=='subPreview')break;
  const id=s.subPreview,k=sourceMeta(id).key;
  registerSource(s,id);s.stopped.delete(k);resetSubUI(categoryOf(id));enter('subDetail',{id:k});break
 }
 case 'demoImport':{
  if(r?.kind!=='importPreview')break;
  const ids=u.kind==='播客'?[0,6,43]:[1,45,46];
  for(const id of ids){registerSource(s,id);s.stopped.delete(sourceMeta(id).key)}
  s.stack.pop();resetSubUI();changeView();afterPaintB('已添加新来源，已订阅的自动跳过');break
 }
 case 'subDetail':
  if(!s.subscriptions.has(v))break;
  enter('subDetail',{id:v,choices:r?.kind==='subs'?subscriptionRows().map(x=>x.key):null});break;
 case 'subAuto':case 'subPause':case 'subStop':{
  const cfg=s.subscriptions.get(v);if(r?.kind!=='subDetail'||r.id!==v||!cfg)break;
  if(op==='subPause'){cfg.paused=!cfg.paused;if(!cfg.paused&&cfg.auto)afterPaintB(refreshFeeds(s,cfg.kind,v))}
  if(op==='subAuto'&&!cfg.paused){
   cfg.auto=!cfg.auto;
   if(cfg.auto)afterPaintB(refreshFeeds(s,cfg.kind,v))
  }
  if(op==='subStop'){s.stopKey=v;s.sheet=op}
  break
 }
 case 'subConfirmStop':{
  if(r?.kind!=='subDetail'||s.sheet!=='subStop'||r.id!==s.stopKey)break;
  const key=s.stopKey,record=s.subscriptions.get(key);if(!record)break;
  s.lastAnchor.set(key,record.anchor);s.stopped.add(key);
  s.subscriptions.delete(key);s.refreshLog.delete(key);s.pending=s.pending.filter(id=>sourceMeta(id)?.key!==key);
  s.sheet='';s.stack.pop();s.panel=current()?.panel||'local';s.open=false;
  if(current()?.kind==='subs')resetSubUI(record.kind);
  afterPaintB('已取消订阅，书架内容已保留');break
 }
 case 'subShelf':{
  const item=manageList(s).find(x=>x.key===v);
  if(!item?.count){afterPaintB('收录后即可在书架查看');break}
  act('cat:'+item.kind);act('source:'+item.first);break
 }
 case 'refresh':case 'subRefresh':{
  const specific=op==='subRefresh',kind=specific?s.subscriptions.get(v)?.kind:u.kind;
  if(kind)afterPaintB(refreshFeeds(s,kind,specific?v:null));break
 }
 case 'subQueue':case 'queue':{
  const key=op==='subQueue'?v:'',media=key?s.subscriptions.get(key)?.kind:u.kind;
  const scopeKeys=key?[key]:subscriptionRows().map(x=>x.key);
  if(media)enter('queue',{key,media,scopeKeys,selected:new Set()});break
 }
 case 'select':if(eligibleQueue().includes(i))toggle(r.selected,i);break;
 case 'subSelectAll':if(r?.kind==='queue'){
  const a=eligibleQueue(),remove=a.every(id=>r.selected.has(id));
  for(const id of a)remove?r.selected.delete(id):r.selected.add(id)
 }break;
 case 'subSlice':
  if(r?.kind==='queue'&&(!v||r.scopeKeys.includes(v))){r.key=v;changeView()}
  break;
 case 'subSwitch':
  if(r?.kind==='subDetail'&&s.subscriptions.get(v)?.kind===s.subscriptions.get(r.id)?.kind){r.id=v;changeView()}
  break;
 case 'plan':if(queueSelection().length)s.sheet=op;break;
 case 'collect':{
  if(s.sheet!=='plan'||r?.kind!=='queue')break;
  const ids=queueSelection();if(!ids.length){s.sheet='';break}
  s.docs.unshift(...ids);s.done.unshift(...ids);s.pending=s.pending.filter(id=>!ids.includes(id));s.stack.pop();
  enter('tasks');afterPaintB('已收录 '+ids.length+' '+subUnit(r.media));break
 }
 default:return false
 }
 return true
}

