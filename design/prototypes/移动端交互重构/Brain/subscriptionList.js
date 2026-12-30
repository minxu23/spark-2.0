'use strict';
function subscriptionList(){
 const {kind,term}=state.subsUI;
 const label='搜索'+subObject(kind)+'或分类';
 return '<div class="subscribeTop"><label class="h searchbox grow">'+ic('search',18)+'<input id="subTerm" type="search" placeholder="'+label+'" aria-label="'+label+'" value="'+esc(term)+'"></label>'+
  B('subAdd',ic('add',16)+'订阅','link','添加订阅')+'</div><div id="subListBody">'+subscriptionListBody()+'</div>'
}
function subscriptionListBody(){
 const u=state.subsUI,stats=subscriptionStats(),rows=subscriptionRows(),unit=subUnit(u.kind);
 const n=rows.reduce((a,r)=>a+r.pending,0),kind=u.kind;
 const pane=(value,label,count)=>B('subPane:'+value,label+'<span>'+count+'</span>','subChoice','','aria-pressed="'+(u.pane===value)+'"');
 const status=n?'待选 '+n+' '+unit:'暂无待选';
 const lead='<div class="subscriptionInbox">'+
  (n?B('queue','<strong>'+status+'</strong>'+ic('go',16),'link','选择收录内容，'+status):'<span class="meta">'+status+'</span>')+
  B('refresh',ic('sync',15)+(u.checked?'刚刚刷新':'刷新'),'link','刷新全部'+kind)+'</div>';
 const sideOpen=wide()&&showSide()&&localPanel()==='分类';
 const filters='<div class="subFilters"><div role="group" aria-label="按订阅状态筛选">'+pane('active','全部',stats.active)+pane('paused','暂停',stats.paused)+pane('empty','未收录',stats.empty)+'</div>'+
  (sideOpen?'':B('panelOpen:分类',ic('filter',17),'ico','按分类筛选'))+'</div>';
 const range=(u.topic||u.term)?'<div class="between subRange"><span class="meta">'+esc(u.topic||'搜索结果')+' · '+rows.length+' 个来源</span>'+link('subClear','清除筛选')+'</div>':'';
 const items=rows.map(r=>{
  const stateText=r.paused?'已暂停':r.auto?'自动检查':'手动刷新';
  const count=r.count?'收录 '+digits(r.count)+' '+unit:'尚未收录';
  return B('subDetail:'+r.key,'<span class="grow"><strong>'+esc(r.name)+'</strong><span class="subByline">'+esc(r.topic)+' · '+count+'</span></span>'+
   '<span class="subTail">'+(r.pending?'<span class="subWaiting">'+r.pending+' '+unit+'待选</span>':'')+'<span>'+stateText+'</span></span>'+ic('go',14),'subRow')
 }).join('');
 const empty=!stats.active?blank('还没有'+kind+'订阅','添加来源后，在这里刷新并选择想收录的内容。','subAdd','添加订阅'):
 blank('没有符合条件的订阅','换个关键词，或看看其他来源。','subClear','查看全部');
 return lead+filters+range+(items||empty)
}

