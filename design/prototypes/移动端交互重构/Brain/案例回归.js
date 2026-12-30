// 在 index.html 页面载入后运行。只读写当前 WebKit 里的合成状态。
(()=>{
 const prev=structuredClone(snapshot()),saveKey=sceneKey,errors=[];let count=0;
 const check=(value,msg)=>{if(!value)throw Error(msg)};
 const click=(name)=>{const b=app.querySelector('[data-act="'+name+'"]');check(b&&!b.disabled,'找不到 '+name);b.click()};
 const field=(key,value)=>{const e=app.querySelector('[data-field="'+key+'"]');check(e,key);e.value=value;e.dispatchEvent(new Event('input',{bubbles:true}))};
 const trial=(name,initial,run)=>{try{scene(initial);run();count++}catch(e){errors.push(name+' '+e.message)}};
 trial('实际入库与处理','intakeB',()=>{
  check(!caseID(18),'入库前提前可见');click('bIngest');check(caseID(18)&&caseID(19),'没有收录');
  click('bShelf');check(current()==null&&state.cat==='全部'&&matchingDocs().length===4,'清单');click('read:18');
  check(!!$('#bAnchor mark')&&state.read.includes(18),'阅读原段');click('back');check(brain().caseOnly,'丢失书架范围')
 });
 trial('提议和确认分离','intakeB',()=>{
  for(const a of ['bIngest','bToday','b:change','bDoc:18','b:decision','b:revision','b:confirmB'])click(a);
  check(brain().seen&&bv().id===2,'已阅自动确认');click('back');check(bv().id===2,'返回后误写');
  click('b:confirmB');click('bConfirm');act('bConfirm');check(bv().id===3&&brain().versions.length===2,'重复写入');
  click('bTomorrow');check(!pendingB()&&bv().id===3&&visibleScene()==='quiet','重复提醒')
 });
 trial('跨原文批注草稿隔离','sourceB',()=>{
  click('bNote');field('note','专属摘录');click('bPanel:关联');click('bDoc:20');click('bNote');
  check(!$('[data-field="note"]').value,'串草稿');field('note','第二份');click('bSaveNote');
  click('bPanel:关联');click('bDoc:18');click('bNote');check($('[data-field="note"]').value==='专属摘录','未能恢复草稿');click('bSaveNote');
  check(state.notes[0].id===18&&state.notes[1].id===20,'批注位置错误')
 });
 trial('全库搜索换读返回','today',()=>{
  click('find');const q=$('#query');q.value='验收';q.dispatchEvent(new Event('input',{bubbles:true}));$('#results [data-act="read:18"]').click();
  click('bPanel:关联');click('bDoc:20');click('back');check($('#query')?.value==='验收','丢失搜索词')
 });
 trial('版本回退与恢复','history',()=>{
  click('bArchive:2');act('b:history');click('bArchive:3');click('back');click('back');
  check(current().recordID===2&&$('#flow').innerText.includes(claim2),'旧版内容错误');click('b:restoreB');click('bRestore');
  check(bv().text===claim2&&bv().id===4&&brain().versions.length===3,'恢复覆盖历史')
 });
 trial('检查并不等于确认','today',()=>{
  click('b:change');click('back');check(brain().seen&&pendingB()&&bv().id===2,'复核状态错误')
 });
 trial('跨入口导航','today',()=>{
  click('b:following');click('b:settingsBrain');click('tab:mine');click('tab:today');
  check(!current()&&activeB()==='today','跟踪设置抢占今天')
 });
 trial('撤权范围','revoked',()=>{
  click('b:checks');click('bDoc:20');check(!!$('#bAnchor mark'),'未撤权资料被挡');
  act('bDoc:18');act('b:confirmB');act('bConfirm');
  check(!app.innerText.includes(doc(18)[5])&&!caseID(18)&&bv().id===2,'已撤权内容可见或可写')
 });
 trial('部分失败后补查','partial',()=>{
  check(!app.innerText.includes('暂无新变化'),'错误静默');click('bRetry');check(brain().mode==='quiet','补查失败')
 });
 trial('普通推荐反馈','discovery',()=>{
  click('bLess');check(!$('#main [data-act="b:discovery"]')&&pendingB(),'推荐反馈屏蔽了反证')
 });
 trial('暂缓与保留','decision',()=>{
  click('b:deferB');click('bDefer:一周后');click('bLater');check(bv().id===2&&brain().defer==='一周后','暂缓误改');
  click('b:decision');click('b:keepB');field('keepReason','等待复测');click('bKeep');
  check(bv().id===2&&brain().record==='等待复测','未记录保留理由')
 });
 trial('已复核当日保留反馈，次日才进入静默','doneB',()=>{
  click('tab:today');
  const lead=$('#main .bMorning').innerText;
  check(visibleScene()==='reviewedB'&&lead.includes('已复核 · 第 3 版')&&!lead.includes('暂无新变化'),'误报当天无变化');
  click('b:doneB');click('bTomorrow');
  check(visibleScene()==='quiet'&&$('#main .bMorning').innerText.includes('暂无新变化'),'次日重复提醒')
 });
 trial('保留原判断后回今天，理由只显示在当日','keepB',()=>{
  field('keepReason','仍缺另一组实验');click('bKeep');click('tab:today');
  check($('#main .bMorning').innerText.includes('仍缺另一组实验')&&bv().id===2,'当天未呈现保留理由');
  click('b:doneB');click('bTomorrow');check(!$('#main .bMorning').innerText.includes('仍缺另一组实验'),'昨日理由占用头条')
 });
 trial('修订理由出现在最终确认页','revision',()=>{
  click('bEditRev');field('reason','<修订>计算和交付分开统计');click('bEditRev');click('b:confirmB');
  check($('#main').innerText.includes('<修订>计算和交付分开统计')&&bv().id===2,'理由丢失或提前保存')
 });
 trial('决定时能够对照同一组完整用时','decision',()=>{
  const rows=all('#main .bChart .bMeasure');
  check(rows.length===2&&rows[0].textContent.includes('10.0')&&rows[1].textContent.includes('9.6'),'缺少同组全程对照')
 });
 trial('暂缓保留关注及全库收录顺序','today',()=>{
  const visible=()=>all('#flow .item').map(el=>el.innerText).join('|');
  const before=visible();
  click('b:decision');click('b:deferB');click('bDefer:收到新证据时');click('bLater');
  check(before&&visible()===before&&$('#flow [data-act="b:upcoming"]'),'暂缓导致相关内容丢失');
  click('b:deferB');click('bDefer:明天');click('back');
  check(brain().defer==='收到新证据时'&&$('#flow .bDeferLine').innerText.includes('等待新证据'),'取消时误改了条件')
 });
 trial('暂停与恢复使用同一复核安排','pausedB',()=>{
  check(visibleScene()==='pausedB'&&$('#flow').innerText.includes('跟踪已暂停'),'暂停后仍承诺定时提醒');
  click('bTrack');check(visibleScene()==='delayed'&&brain().tracking&&brain().defer==='收到新证据时','未恢复原条件');
  click('b:deferB');click('bDefer:一周后');click('bLater');
  check($('#flow').innerText.includes('一周后复核')&&bv().id===2,'安排未更新')
 });
 trial('报告与版本','doneB',()=>{
  click('b:reportB');for(const name of ['摘要','洞见','全文']){click('bReport:'+name);check($('#flow').innerText.includes('第 3 版'),'报告版本漂移')}
 });
 trial('研究选材','materialsB',()=>{
  click('bSelect');click('pickDoc:3');click('submitPicked');check(brain().extras?.includes(3)&&pageB()==='materialsB','手选未回到研究材料')
 });
 trial('编辑草稿与原段之间往返','revision',()=>{
  click('bEditRev');field('draft','<p>验证草稿</p>');click('bEditRev');click('bDoc:18');click('back');
  const s=structuredClone(snapshot());scene('today');applySnapshot(s);
  check($('#flow').innerText.includes('<p>验证草稿</p>')&&bv().id===2,'草稿丢失或提前确认')
 });
 for(const a of [true,false])for(const b of [true,false])trial('澄清和思辨 '+a+b,'researchB',()=>{
  if(a)click('bSwitch:clarify');if(b)click('bSwitch:debate');click('bExample');click('bAsk');
  if(a)click('bLab:cycle');if(b)click('bLab:scope');check(brain().dialog.length===1,'未完成查证');
  click('bDoc:18');click('back');check(brain().dialog.length===1&&pageB()==='researchB','查证返回丢失会话')
 });
 sceneKey=saveKey;applySnapshot(prev);
 return JSON.stringify({count,errors})
})()
