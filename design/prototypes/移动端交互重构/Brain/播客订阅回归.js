// 用点击、搜索和取消操作验证书架与订阅彼此独立。只对离线原型运行。
(()=>{
 const prev=structuredClone(snapshot()),oldKey=sceneKey,errors=[];let count=0;
 const check=(v,t)=>{if(!v)throw Error(t)};
 const button=a=>app.querySelector('[data-act="'+a+'"]');
 const hit=a=>{const b=button(a);check(b&&!b.disabled,'缺少 '+a);b.click()};
 const search=(id,q)=>{const el=$(id);el.value=q;el.dispatchEvent(new Event('input',{bubbles:true}))};
 const test=(k,run)=>{count++;try{scene(k);run()}catch(e){errors.push(k+' '+e.message)}};
 const allCount=()=>{if(!showSide()||localPanel()!=='分类')hit('podFilter'),hit('topicMenu');let count=$('#sideList [data-act="topic:all"] .meta').textContent;if(!wide())hit('aside');return count.replaceAll(',','')};
 const setScope=k=>{hit('podFilter');hit('podScope:'+k)};
 test('shows',()=>{
  check(allCount()==='60 档节目','全部节目计数');
  hit('catalogView:docs');check(allCount()==='3291 期','全部期数');
  setScope('single');check(allCount()==='18 期','单独收录');hit('catalogView:groups');check(allCount()==='14 档节目','独立来源计数');
  search('#term','工程现场');check(allCount()==='1 档节目','单集查找');hit('catalogView:docs');check(allCount()==='2 期','单集查找按期统计');
 });
 test('shows',()=>{
  setScope('following');check(allCount()==='3 档节目','空订阅混入书架');setScope('unfollowed');check(allCount()==='57 档节目','历史范围');
  setScope('playlist');check(allCount()==='11 期','播放列表计数')
 });
 test('subs',()=>{
  check(subscriptionStats().active===4&&subscriptionStats().empty===1,'订阅数与空来源');
  search('#subTerm','科学');check(subscriptionRows().length===1,'名称搜索');hit('subDetail:播客-science');
  check(!button('subShelf:播客-science'),'空来源可以打开书架');
  hit('subRefresh:播客-science');hit('subRefresh:播客-science');check(state.pending.filter(i=>i===42).length===1,'刷新重复');
  hit('subQueue:播客-science');hit('select:42');hit('plan');hit('collect');act('collect');
  check(state.docs.filter(i=>i===42).length===1&&state.done.filter(i=>i===42).length===1,'重复收录');
  act('cat:播客');check(!!button('source:42')&&allCount()==='61 档节目','首次收录后书架漏节目');
  act('subs');hit('refresh');check(!state.pending.includes(42),'入库后重新待选')
 });
 test('subDetail',()=>{
  hit('subAuto:播客-studio');hit('subPause:播客-studio');
  check(isFollowing(0)&&state.subscriptions.get('播客-studio').paused&&!button('subRefresh:播客-studio'),'暂停状态');
  hit('subPause:播客-studio');check(!!button('subRefresh:播客-studio'),'恢复更新');
  hit('subStop:播客-studio');hit('dismiss');check(isFollowing(0),'返回即取消订阅')
 });
 test('subStop',()=>{
  const n=state.docs.length;state.star.add(0);state.notes.push({id:0,text:'取消后保留'});state.progress[0]=68;
  hit('subConfirmStop');check(!isFollowing(0)&&!state.pending.includes(8)&&state.pending.includes(9),'移除范围错误');
  hit('refresh');check(!state.pending.includes(8),'刷新恢复已退订来源');
  act('cat:播客');hit('source:0');hit('oneJoin:0');hit('oneConfirm:0');
  check(isFollowing(0)&&state.docs.length===n&&state.star.has(0)&&state.notes.some(x=>x.id===0)&&state.progress[0]===68,'重新订阅丢历史')
 });
 test('queue',()=>{
  hit('plan');hit('dismiss');check(current().selected.size===2,'退回丢选择');hit('plan');hit('collect');
  check(state.pending.includes(10)&&!state.pending.includes(8)&&state.done.length===2,'未选内容未保留');
  act('subs');hit('refresh');check(!state.pending.includes(8)&&!state.pending.includes(9),'历史去重')
 });
 test('subFeeds',()=>{
  check(subscriptionRows().every(x=>x.kind==='信息'),'信息和播客混放');hit('queue');check(eligibleQueue().every(i=>categoryOf(i)==='信息'),'待选混入播客');hit('select:44');hit('plan');hit('collect');check(sourceDocs(1).includes(44),'信息归错源')
 });
 test('subAdd',()=>{
  hit('subPreview:0');check(!button('subAccept'),'重复订阅入口');hit('subAdd');hit('subPreview:43');hit('subAccept');
  check(isFollowing(43)&&!state.docs.includes(43),'添加来源就写入书架');hit('subRefresh:播客-design');check(state.pending.includes(43),'首次刷新无结果')
 });
 test('subPaused',()=>{check(subscriptionRows().length===1&&subscriptionRows()[0].paused,'暂停筛选')});
 test('oneJoined',()=>{
  hit('subDetail:single-field');hit('subRefresh:single-field');check(state.pending.includes(26),'节目更新');
  act('oneAdd');hit('oneExample');hit('oneAccept');check(!state.pending.includes(26)&&state.standalone.has(26),'手动收录与待选重复');act('subs');hit('refresh');check(!state.pending.includes(26),'手动收录后再出现')
 });
 test('oneJoined',()=>{
  hit('subDetail:single-field');hit('subRefresh:single-field');hit('subQueue:single-field');hit('select:26');hit('plan');hit('collect');
  check(sourceDocs(26).length===3&&!state.standalone.has(26)&&allSingles().length===18,'订阅选集和单独收录混淆')
 });
 test('subs',()=>{
  search('#subTerm','慢速思考');hit('queue');check(eligibleQueue().join()=== '9','搜索范围外的待选');
  hit('select:9');hit('plan');hit('collect');check(state.pending.includes(10)&&state.done.join()==='9','过滤范围串用')
 });
 test('subs',()=>{
  hit('queue');
  const source=key=>{if(!showSide())hit('aside');hit('subSlice:'+key)};
  source('播客-studio');hit('subSelectAll');source('播客-slow');hit('select:9');
  check(queueSelection().length===3,'切换来源丢失勾选');hit('plan');hit('dismiss');source('播客-studio');hit('subSelectAll');
  check(queueSelection().join()==='9','取消全选错误清空其他来源')
 });
 test('subStop',()=>{
  hit('subConfirmStop');hit('subAdd');hit('subPreview:0');hit('subAccept');hit('subRefresh:播客-studio');
  check(eligibleQueue().length===0&&state.pending.includes(8)&&state.pending.includes(10)&&!state.pending.includes(0),'重新订阅后刷新异常');
  const old=state.docs.length;hit('back');hit('importPreview');hit('demoImport');check(subscriptionStats().active===5&&state.docs.length===old,'订阅导入重复或意外入库')
 });
 test('subEmpty',()=>{
  hit('subDetail:播客-science');hit('subAuto:播客-science');check(state.pending.includes(42)&&!state.docs.includes(42),'自动检查等同收录');
  hit('subPause:播客-science');hit('subStop:播客-science');hit('subConfirmStop');check(!state.pending.includes(42)&&!isFollowing(42),'停止后待选残留')
 });
 test('subAdd',()=>{
  search('#feedURL','https://example.invalid/feed');hit('subLink');check(!!$('.oneError')&&!button('subAccept'),'未知链接直接添加');
  search('#feedURL',exampleFeedURL(43));hit('subLink');hit('subAccept');check(isFollowing(43),'示例订阅未成功')
 });
 sceneKey=oldKey;applySnapshot(prev);return JSON.stringify({count,errors})
})()
