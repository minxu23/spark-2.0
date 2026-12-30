'use strict';
// 独立离线样例。可比较实验与转载共用 observation，资料本身各有稳定 ID。
const topicName='面向 RSI 的基础设施';
const claim2='在验收标准相同的情况下，提高并行度可以让完整实验周期缩短约三成。';
const claim3='在这组任务中，提高并行度让计算用时缩短 35%，但排队和返工抵消了大部分收益，完整周期只缩短 4%。';
const examples=[
 ['论文','澄明实验室','07:12','并行实验的真实耗时：从提交到验收','20 组配对实验。相同的验收门槛下，计算节省的时间大半消耗在等待与重试上。','计算用时由 6.0 小时降至 3.9 小时。计入排队、失败重试与验收后，全程从 10.0 小时降至 9.6 小时，降幅为 4%。'],
 ['剪藏','系统观察','07:28','计算环节提速，为何没有提前交付？','对澄明实验室同一批配对实验的解读，未提供新的测量。','本文转述澄明实验室的 20 组配对实验。计算时间缩短 35%，交付时间仅缩短 4%。'],
 ['论文','远川计算组','12/12','并行度对模型迭代速度的影响','原判断的依据。记录了工作进程的运行时间，未覆盖排队与验收。','固定输入和硬件后，运行用时由 6 小时降至 4.2 小时。计时始于工作进程就绪，止于最后一个计算任务完成。'],
 ['剪藏','计算手记','12/28','单个算子的吞吐能预测交付速度吗？','研究者报告了算子吞吐峰值。单项测试还无法推断完整实验的耗时。','这次测试只记录单个算子每秒处理的样本数，没有测量完整训练任务。']
];
const evidenceKinds=['独立复测','同源解读','原始依据','背景材料'];
const relationWhy=['记录了从提交到验收的全程，可以检查原判断。','转述同一组实验，不能多算一次验证。','只计进程运行时间，结论曾外推到完整周期。','只测单个算子的吞吐，无法证明交付更快。'];
function newBrain(){
 return {mode:'challenge',seen:false,tracking:true,watch:typeof watchSeed==='function'?watchSeed():{},basis:2,
 versions:[{id:2,text:claim2,date:'12 月 12 日',why:'依据远川计算组的运行计时，推测完整周期也会缩短。',proof:20}],
 decision:'',keepReason:'',draft:claim3,reason:'补入排队、失败重试与验收时间，收窄到本次测试范围。',defer:'明天',draftQuestion:'',dialog:[],frame:'比较同一任务、硬件和验收标准下的完整周期。单独核算排队、重试和验收，再查每次成功实验的 GPU 小时。',clarify:false,debate:false,reportTab:'摘要',archiveID:2,source:18,selected:'',watchCost:false,note:'',noteDrafts:{},labStep:0};
}
const brain=()=>state.brain, bv=()=>brain().versions.at(-1), restricted=()=>brain().mode==='revoked';
const pageB=()=>current()?.kind==='brain'?current().id:'';
const caseID=i=>i>=18&&i<=21&&state.docs.includes(i);
const showLab=()=>!!state.brain&&state.docs.length&&!(state.brain.legacy&&state.tab==='review');
const homeB=()=>!current()&&showLab()&&['today','review'].includes(state.tab);
const isBrainPage=()=>!!pageB()||homeB();
const brainTab=p=>['change','checks','upcoming','discovery'].includes(p)?'today':['intakeB','receiptB','sourceB'].includes(p)?'shelf':['settingsBrain','following'].includes(p)?'mine':'review';
const activeB=()=>pageB()?brainTab(pageB()):state.tab;
const pendingB=()=>brain().mode==='challenge'&&!brain().decision&&bv().id===2;
const reviewedTodayB=()=>brain().mode==='challenge'&&['saved','keep'].includes(brain().decision);
const bnav=(p,text,cls='bLink',attrs='')=>B('b:'+p,text,cls,'',attrs);
const bbutton=(a,text,cls='bLink',attrs='')=>B(a,text,cls,'',attrs);
const bgo=(p,t)=>bnav(p,t+ic('next',16));
const btag=(t,c='jade')=>`<span class="blabel" style="--tone:var(--${c})">${t}</span>`;
const btitle=(k,t,p='')=>`<header class="bIntro">${k}<h1>${t}</h1>${p?'<p>'+p+'</p>':''}</header>`;
const bsection=(t,more='')=>`<div class="bSection"><h2>${t}</h2>${more}</div>`;
const bactions=(...a)=>`<div class="bActions">${a.join('')}</div>`;
const bprimary=(a,t)=>bbutton(a,t,'bBtn');
const bline=(a,k,t,n='',arrow=true)=>bbutton(a,`<span class="bGrow">${k}<strong>${t}</strong>${n?'<small>'+n+'</small>':''}</span>${arrow?ic('go',15):''}`,'bLine');
const bpaper=(label,body,op='')=>`<section class="bPaper">${label}<p>${body}</p>${op}</section>`;
const bnote=t=>`<p class="bNote">${t}</p>`;
function compareChart(){
 return `<figure class="bChart" aria-label="串行与并行的平均完整耗时对比，计算时间减少 2.1 小时，其他用时增加 1.7 小时">
 <figcaption><b>每轮实验的平均用时</b><span><i></i>计算　<i></i>排队、重试与验收</span></figcaption>
 ${[['原方案','60','40','10.0'],['并行后','39','57','9.6']].map(([t,a,b,n])=>`<div class="bMeasure"><span>${t}</span><div><i style="width:${a}%">${(a/10).toFixed(1)}</i><i style="width:${b}%">${(b/10).toFixed(1)}</i></div><b>${n} 小时</b></div>`).join('')}</figure>`
}
function bSource(i,quote=false){
 if(!caseID(i))return '';
 const d=doc(i);
 return bline('bDoc:'+i,btag(evidenceKinds[i-18],['jade','azure','violet','sub'][i-18])+'<span class="bBy">'+d[1]+'</span>',d[3],quote?'“'+d[5]+'”':relationWhy[i-18])
}
const deferredB=()=>brain().mode==='challenge'&&brain().decision==='later';
const onEvidenceB=when=>when==='收到新证据时';
function scheduleB(when=brain().defer){
 const s=brain();
 if(!onEvidenceB(when))return when+'复核';
 if(!s.tracking)return '等待新证据 · 跟踪已暂停';
 if(s.watch.frequency==='manual')return '等待新证据 · 手动检查';
 return '等待新证据';
}
function trackingStatusB(){
 const s=brain();
 return !s.tracking?'该主题已暂停自动检查':s.watch.frequency==='manual'?'仅手动检查':'检查计划 · '+watchSummary()
}
function deferredLineB(){
 const s=brain();
 const resume=onEvidenceB(s.defer)&&!s.tracking?bbutton('bTrack','恢复跟踪'):onEvidenceB(s.defer)&&s.watch.frequency==='manual'?bnav('settingsBrain','调整检查方式'):'';
 return '<section class="bDeferLine">'+bnav('deferB','<span>'+btag('已暂缓','sub')+'<strong>并行实验周期</strong><small>'+scheduleB()+'</small></span>'+ic('go',14),'bArrange')+
 '<div>'+resume+bnav('decision','现在复核','bQuiet')+'</div></section>'
}
function changeText(){
 const s=brain();
 if(restricted())return '一份引用资料已撤权';
 if(s.mode==='partial')return '还有一个来源未能检查';
 if(s.mode==='due')return '今天到了约定的复核日';
 if(s.mode==='repost')return '暂无新的独立证据';
 if(reviewedTodayB())return s.decision==='keep'?'已保留原判断':bv().id>3?'已恢复此前的判断':'计算用时少了 35%，全程只缩短 4%';
 if(s.mode==='quiet'||bv().id>2)return '关注的事项暂无新变化';
 return '计算用时少了 35%，全程只缩短 4%';
}
function todayB(){
 const s=brain(),fresh=pendingB(),c=s.mode,reviewed=reviewedTodayB();
 if(c==='before')return primaryHeader('<span class="date">12 月 30 日</span>',focusEntry())+'<div class="content"><div class="brain">'+btitle(btag('本机资料库'),'有两份资料待收录','收录后可核对它们是否会影响已有判断。')+bprimary('b:intakeB','查看待收录')+resumeLine()+'</div></div>';
 const copy=restricted()?'原文和摘录已隐藏。恢复访问前，依赖这条证据的修订暂不可确认。':
 c==='partial'?'已核对 2 个来源。澄明实验室暂时离线，最后一次检查成功是昨天 18:20。':
 c==='due'?'还没有可比的成本记录。没有新文章，仍需核对每次成功实验的 GPU 小时。':
 c==='repost'?'新文章引用了已经看过的测量。书架保留两篇资料，这项判断只记一次实验。':
 fresh?'算上排队和返工，整轮实验只省了 24 分钟。这组独立测量挑战了你对并行度的判断。':
 reviewed?esc(s.decision==='keep'?s.record:bv().text):'07:30 已查完 3 个来源。没有新的独立证据，也没有到期未决问题。';
 const visit=reviewed?bgo('doneB','查看复核结果'):fresh?bgo('change','查看变化'):c==='partial'?bbutton('bRetry','补查来源'):c==='due'?bgo('upcoming','查看待核项'):bgo('checks','查看检查记录');
 const label=reviewed?'已复核 · 第 '+bv().id+' 版':fresh?(s.seen?'已阅 · 待复核':'一项判断待复核'):c==='partial'?'检查未完成':c==='due'?'到期未决':restricted()?'访问已变更':'已检查';
 const active=fresh||reviewed||deferredB();
 const lines=active?bsection('值得关注',bnav('following','管理关注'))+
 (s.less||!s.watch.interests[0].enabled?'':bline('b:discovery',btag('新线索','azure'),'单个算子的提速能预测交付时间吗？','算力成本 · 1 篇关联阅读'))+
 bline('b:upcoming',btag('即将到期','violet'),'每次成功实验用了多少 GPU 小时？','明天复核 · 尚缺失败运行记录'):'';
 const recent=state.docs.filter(i=>i!==state.resume&&!(active&&caseID(i))).slice(0,4);
 return primaryHeader('<span class="date">'+(c==='due'||c==='quiet'||c==='partial'||c==='repost'?'12 月 31 日':'12 月 30 日')+'</span>',focusEntry())+`<div class="content"><div class="brain">
 ${deferredB()?deferredLineB():`<section class="bMorning"><div class="between">${btag('今日简报','amber')}${bnav(reviewed?'history':fresh?'decision':'checks',label+ic('go',13),'bQuiet')}</div>
 <h1>${fresh?bbutton('b:change',changeText(),'bHeadline'):changeText()}</h1><p class="${reviewed?'bResolved':''}">${copy}</p>${bactions(visit,fresh||reviewed?bbutton('bDoc:18','查看原段','bQuiet'):bnav('following','我的关注','bQuiet'))}</section>`}
 ${lines}${resumeLine()}${bsection('最近收录',link('cat:全部','全部资料'))}${recent.map(i=>item(i)).join('')}</div></div>`
}
function changeB(){
 if(restricted())return deniedB();
 return btitle(btag('判断受到挑战','amber'),'计算省了 2.1 小时，为何只提前了 24 分钟？','12 月 30 日 · 澄明实验室 · 20 组配对任务')+
 compareChart()+bpaper(btag('原判断 · 第 2 版','violet'),claim2)+
 '<p>原研究只计计算用时。新实验把排队、重试和验收也算了进去。计算省下 2.1 小时，其他环节多花了 1.7 小时。</p>'+
 bactions(bprimary('bDoc:18','核对原段'),bgo('decision','进入复盘'))+bsection('这次新增的资料')+bSource(18)+bSource(19)+bnote('两篇资料来自同一组实验。已阅只记录阅读状态。')
}

const dossier=[
 ['实验设计','两组方案使用相同硬件、输入数据与验收门槛。每个任务执行两次，比较原方案和并行方案。','表 2　从任务提交到验收','失败后重试的等待时间计入总时长。实验中两组的设备数量相同，队列负载会随时段变化。','适用范围','结果只覆盖这一批任务，不能直接推算每次成功实验消耗的 GPU 小时。'],
 ['报道来源','本文根据澄明实验室的实验日志编写，使用原报告表 2 的平均值。','一笔容易漏算的时间账','算得快，未必能更早交付。排队、重试与验收也占用时间。','资料关系','这篇解读没有新增实验。回到原始论文可核对测量方法。'],
 ['研究设置','远川计算组用固定输入检验是否能用并行方式缩短迭代时间。','运行时间记录','此处计时区间没有覆盖提交和验收，也没有计入失败重试。','进一步的问题','真实开发中，节省的计算时间能否同样转化为更早的交付？'],
 ['测试对象','将一个计算密集型算子放到多台设备上同时运行，观察稳定负载下的吞吐变化。','测量范围','峰值数据仅说明单个环节的潜力。','对比限制','若要评估实验交付时间，还需要取得排队、重试和验收记录。']
];
function deniedB(){
 return btitle(btag('暂不可用','amber'),'这条依据的访问权限已变化','原文与引用已隐藏。可以继续查看已有研究，暂时无法根据这条资料确认新判断。')+bactions(bgo('checks','查看检查记录'),bnav('topicB','返回研究主题'))
}
function sourceB(){
 const i=brain().source;
 if(!caseID(i))return deniedB();
 const d=doc(i),[a,b,c,e,f,g]=dossier[i-18];
 return `<article class="bArticle">${btitle(btag(d[0],'azure')+'<span class="bBy">'+d[1]+' · 12 月 '+[30,30,12,28][i-18]+' 日</span>',d[3])}
 ${pdfLink(i)}<div class="bSourceTools">${bbutton('starB',ic('star',19)+(state.star.has(i)?'已星标':'星标'),'bQuiet'+(state.star.has(i)?' lit':''),'aria-pressed="'+state.star.has(i)+'"')}${bbutton('bNote','批注','bQuiet')}${bbutton('bPanel:关联','关联'+ic('drawer',16))}</div>
 <h2>${a}</h2><p>${b}</p><h2>${c}</h2><p id="bAnchor"><mark>${d[5]}</mark></p>
 ${state.notes.filter(n=>n.id===i).map(n=>bnote('批注　'+esc(n.text))).join('')}
 ${brain().writing?entryB('note','给原段写批注','bSaveNote','保存批注'):''}
 <div class="bAfter">${btag(evidenceKinds[i-18],i===18?'amber':'jade')}${bgo('decision','复核判断')}</div>
 <p>${e}</p><h2>${f}</h2><p>${g}</p></article>`
}
function entryB(key,title,op,save,rows=3){
 return `<label class="bField">${title}<textarea rows="${rows}" data-field="${key}" maxlength="480" placeholder="${title}">${esc(brain()[key]??'')}</textarea></label>`+bactions(bprimary(op,save))
}
function reviewB(){
 const s=brain(),pending=pendingB()||s.decision==='later',held=restricted();
 if(s.mode==='before')return primaryHeader('<span class="date">研究主题</span>')+'<div class="content"><div class="brain">'+btitle(btag('第 2 版'),topicName,claim2)+bSource(20)+bgo('intakeB','查看待收录')+'</div></div>';
 const top=primaryHeader('<span class="date">研究主题</span>',link('newTopic','新建','add'));
 const sample=btitle(btag(held?'引用受限':deferredB()?scheduleB():pending?'一项待复核':'已复核 · 第 '+bv().id+' 版',pending||held?'amber':'jade'),'提高并行度，实验就能更早完成吗？',held?'一项来源权限已变化，相关引用暂不可用。':pending?'新实验把计时范围延长到了任务验收。原判断依据的只是计算用时。':esc(bv().text));
 return top+`<div class="content"><div class="brain">
 <section class="bMorning">${sample}${bactions(deferredB()?bnav('deferB','调整复核安排'):bprimary(held?'b:checks':pending?'b:decision':'b:history',held?'检查权限':pending?'复核判断':'查看记录'),bnav('topicB','打开研究主题'))}</section>
 ${bsection('继续研究',bnav('researchB','向 Spark 提问'))}
 ${bline('b:topicB',btag('研究主题','azure'),topicName,'第 '+bv().id+' 版 · '+(s.tracking?'持续跟踪':'跟踪已暂停'))}
 ${bline('b:upcoming',btag('待查证','violet'),'每次成功实验用了多少 GPU 小时？','等待失败运行记录')}
 ${bline('bLegacy',btag('其他研究','sub'),esc(state.topic||'从书架选材'),'研究材料与对话')}
 ${bsection('研究档案')+row('notes','note','读书笔记',state.notes.length)+row('b:reportB','report','复盘报告','第 '+bv().id+' 版')}</div></div>`
}
const dossierTabs={topicB:'概览',researchB:'研究',materialsB:'材料',reportB:'报告'};
function tabsB(tabs,key,op='b'){
 return `<div class="bTabs">${Object.entries(tabs).map(([p,t])=>bbutton(op+':'+p,t,'bTab','aria-pressed="'+(p===key)+'"')).join('')}</div>`
}
function themeB(p){
 const s=brain(),v=bv(),held=restricted();
 let main='';
 if(p==='topicB'){
  main=bpaper(btag('当前判断 · 第 '+v.id+' 版','violet'),esc(v.text),bactions(deferredB()?bnav('deferB',scheduleB()+ic('go',14)):'',bgo('decision',pendingB()?'复核新证据':deferredB()?'现在复核':'查看复核'),bnav('history','历史版本','bQuiet')))+
  bsection('研究进展')+bline('b:change',btag('12 月 30 日','amber'),held?'新增依据已受限':'计算提速与交付时间出现差距',held?'需要恢复权限':'独立复测 · 另有 1 篇同源报道')+
  bline('b:upcoming',btag('未决问题','violet'),'完整成本会下降吗？','还缺失败运行的成本记录')+
  bactions(bbutton('bTrack',s.tracking?'暂停跟踪':'恢复跟踪'),bnav('following','管理关注','bQuiet'))
 }else if(p==='researchB'){
  const toggle=(k,l)=>bbutton('bSwitch:'+k,l+ic(s[k]?'check':'add',15),'bOpt','aria-pressed="'+s[k]+'"');
  main=bsection('研究框架',bbutton('bEdit',s.edit?'完成编辑':'编辑'))+
   (s.edit?entryB('frameDraft','本轮要核对什么','bEdit','保存框架',4):'<p>'+esc(s.frame)+'</p>')+
   bactions(toggle('clarify','深度澄清'),toggle('debate','思辨模式'))+
   bnote('只查本机示例 · 不联网、不调用模型')+
   s.dialog.map(d=>bpaper(btag(esc(d.question),'violet'),esc(d.answer),d.id&&caseID(d.id)?bbutton('bDoc:'+d.id,'核对原段'):'' )).join('')+
   (s.labStep?bpaper(btag(s.labStep===1?'先澄清':'反方提问','amber'),s.labStep===1?'你要比较进程运行时间，还是从提交到验收的完整周期？':'20 组任务的队列负载会变化。能把全部差异归因于并行度吗？',bactions(...(s.labStep===1?[bbutton('bLab:cycle','完整周期'),bbutton('bLab:run','计算时间')]:[bbutton('bLab:scope','限定范围')]),bbutton('bLab:skip','跳过','bQuiet'))):
   entryB('draftQuestion','向 Spark 提问','bAsk','查阅示例材料',2)+bbutton('bExample','试问「节省的时间去了哪里？」','bQuiet'))
 }else if(p==='materialsB'){
  main=bsection('研究材料',bbutton('bSelect','从书架选材'))+
   bnote(held?'两条相关记录已隐藏。':'4 份资料 · 2 组实验 · 1 篇同源解读 · 1 份背景')+
   [18,20,19,21].map(i=>bSource(i)).join('')+
   (s.extras||[]).filter(i=>state.docs.includes(i)).map(i=>bline('read:'+i,btag('手选 · 待核对','sub'),esc(doc(i)[3]),esc(doc(i)[1]))).join('')
 }else{
  const t=s.reportTab;
  main=bactions(...['摘要','洞见','全文'].map(n=>bbutton('bReport:'+n,n,'bOpt','aria-pressed="'+(n===t)+'"')))+
   btitle(btag('研究报告 · 第 '+v.id+' 版'),'并行度与实验周期')+
   (t==='摘要'?'<p>'+esc(v.text)+'</p>':t==='洞见'?'<p>先问时钟何时开始、何时停止。计算速度只解释了一部分交付时间。</p>':
   '<h2>问题与结论</h2><p>'+esc(v.text)+'</p><h2>依据</h2><p>'+esc(v.why)+'</p><h2>尚待验证</h2><p>需要在相同队列负载下复测，并补齐失败运行的 GPU 小时。</p>')+bSource(v.proof,true)+bgo('history','查看历史版本')
 }
 return `<div class="bTopic"><h1>${topicName}</h1>${tabsB(dossierTabs,p)}${main}</div>`
}
function decisionB(){
 const s=brain(),v=bv();
 if(restricted())return deniedB();
 if(v.id>2||s.decision==='keep')return doneB();
 return btitle(btag('判断 01 · 第 2 版','violet'),'提高并行度，能缩短完整实验周期吗？')+
 bpaper(btag('原判断','sub'),claim2)+
 bsection('三成的估计从何而来？',bnav('materialsB','全部材料'))+
 bline('bDoc:20',btag('原研究 · 远川计算组','violet'),'仅计算运行时间，6.0 → 4.2 小时','原判断把计算环节节省的 30% 用在了整个周期上。')+
 bline('bDoc:18',btag('独立复测 · 澄明实验室','jade'),'计算用时缩短 35%，从提交到验收只缩短 4%')+
 '<div class="bCompact">'+compareChart()+'</div>'+
 bnote('复测中，排队、重试和验收多用了 1.7 小时。两组实验负载不同，结论应限定在本次复测。')+
 bactions(bprimary('b:revision','对照修订'),bnav('keepB','保留判断'),bnav('deferB','暂缓'))+bgo('researchB','继续查证')
}
function revisionB(){
 const s=brain();
 if(restricted())return deniedB();
 if(bv().id>2)return doneB();
 return btitle(btag('修订草稿','amber'),'把判断限定到这组实验')+
 bpaper(btag('修订前 · 第 2 版','sub'),claim2)+
 `<section class="bPaper proposed">${btag('拟修订 · 第 3 版')}<p>${esc(s.draft)}</p>${bbutton('bEditRev','编辑文字与理由')}</section>`+
 (s.editRev?`<label class="bField">新判断<textarea rows="4" data-field="draft" maxlength="480">${esc(s.draft)}</textarea></label>`+entryB('reason','修订理由','bEditRev','完成编辑',2):
 bnote('修订理由　'+esc(s.reason))+bactions(bprimary('b:confirmB','确认前核对'),bnav('deferB','暂缓')))+bbutton('bDoc:18','再看一次原段')
}
function doneB(){
 const v=bv(),s=brain();
 return btitle(btag(s.decision==='keep'?'保留原判断':'已确认 · 第 '+v.id+' 版'),s.decision==='keep'?'原判断已保留':v.id>3?'已从旧版恢复':'第 3 版已保存',esc(v.text))+
 bnote('本次复核　'+esc(s.record||v.why))+bactions(bgo('history','查看版本记录'),bnav('reportB','阅读报告'))+
 bsection('下一次跟踪')+bnote(s.tracking?'按当前确认的版本比较新资料。同一报道再次出现时，不重复提醒。':'此主题已暂停自动跟踪。')+
 bactions(bbutton('bTrack',s.tracking?'暂停跟踪':'恢复跟踪'),bnav('settingsBrain','跟踪设置'))+
 bactions(bprimary('bTomorrow','预览翌日简报'),bnav('topicB','回到主题'))
}
function checksB(){
 const s=brain(),partial=s.mode==='partial',rev=restricted();
 return btitle(btag('上次检查 · 07:30','azure'),partial?'2 / 3 个来源已检查':rev?'1 个来源受限':'3 个来源已检查',partial?'缺少一个来源，无法判断是否有新变化。':rev?'已隐藏相关原文和引用。':'同一实验的转载合并计数。个人偏好不会隐藏研究中的重要反证。')+
 ['澄明实验室','系统观察','远川计算组'].map((x,i)=>row('bDoc:'+[18,19,20][i],'',x,i===0&&partial?'昨天 18:20':rev&&i<2?'已隐藏':'今天 07:30',!rev||i===2)).join('')+
 (partial?bactions(bprimary('bRetry','补查未覆盖的来源')):bnote('上次检查仅覆盖已指定的来源。'))+
 bsection('跟踪范围')+bline('b:following',btag(s.tracking?'跟踪中':'已暂停'),topicName,trackingStatusB())+bnav('settingsBrain','调整检查时间')
}
const brainTitles={intakeB:'待收录',receiptB:'入库结果',change:'变化详情',sourceB:'原文',checks:'检查记录',following:'我的关注',settingsBrain:'跟踪设置',decision:'复核判断',revision:'修订对照',confirmB:'确认修订',history:'历史版本',archiveB:'历史判断',restoreB:'恢复确认',doneB:'复核记录',upcoming:'未决问题',discovery:'新线索',keepB:'保留判断',deferB:'安排复核',topicB:'研究主题',materialsB:'研究主题',reportB:'研究主题',researchB:'研究主题'};
function otherB(p){
 const s=brain(),v=bv(),a=s.versions.find(x=>x.id===current()?.recordID)||v;
 if(p==='intakeB')return btitle(btag('模拟收录 · 本机资料库','azure'),'发现两份关于并行实验的资料','一篇论文和一篇解读，来自两个不同的来源。')+
  [18,19].map(i=>bpaper(btag(doc(i)[1],i===18?'azure':'violet'),doc(i)[3])).join('')+
  bactions(bprimary('bIngest',caseID(18)?'查看收录结果':'收录这两篇'),bbutton('back','返回书架'))+bnote('此演示只改变预览中的模拟资料。');
 if(p==='receiptB')return btitle(btag('书架 · 已收录','jade'),'两份资料，一组新实验','澄明实验室发布原始记录，系统观察引用同一组测量。两篇可以分别阅读，只新增一项独立依据。')+
  bline('bToday',btag('一项判断待复核','amber'),'提高并行度，实验就能更早完成吗？','转到今天查看变化')+bactions(bprimary('bToday','去今天查看'),bbutton('bShelf','在书架中查看'))+bSource(18)+bSource(19);
 if(p==='following'||p==='settingsBrain')return watchBody(p)+(p==='following'&&s.watchCost?bsection('未决问题')+bline('b:upcoming',btag('跟踪中'),'每次成功实验用了多少 GPU 小时？','12 月 31 日到期'):'');
 if(p==='confirmB')return btitle(btag('第 2 版 → 第 3 版','jade'),'保存为新版本？',esc(s.draft))+bpaper(btag('修订理由','sub'),esc(s.reason))+bnote('旧版及其引用仍保留。后续检查会与新判断比较。')+bactions(bprimary('bConfirm','确认并保存第 3 版'),bbutton('back','返回编辑'));
 if(p==='keepB')return btitle(btag('第 2 版','violet'),'保留原判断',claim2)+bnote('新证据会留在材料中。记录原因，不创建新版本。')+entryB('keepReason','暂时保留的理由','bKeep','确认保留');
 if(p==='deferB'){
  const choice=current().choice||s.defer;
  const how=onEvidenceB(choice)?!s.tracking?'已暂停跟踪。恢复前，这个主题不会自动检查新证据。':
   s.watch.frequency==='manual'?'目前只手动检查。发现新证据后，这项判断将回到待复核。':
   '按当前检查计划寻找新证据。有了新证据，这项判断才会回到待复核。':
   '按所选日期回到待复核，不受主题自动跟踪开关影响。';
  return btitle(btag(deferredB()?'调整复核安排':'暂缓判断','violet'),'何时再检查并行实验的判断？','保留第 2 版，只更改复核时间。')+
   bactions(...['明天','一周后','收到新证据时'].map(t=>bbutton('bDefer:'+t,t,'bOpt','aria-pressed="'+(choice===t)+'"')))+bnote(how)+
   bactions(bprimary('bLater',deferredB()?'保存安排':'安排复核'),bbutton('back','取消'))
 }
 if(p==='history')return btitle(btag('判断记录','violet'),'实验周期与并行度')+
  (s.record?bnote('最近复核　'+esc(s.record)):'')+
  [...s.versions].reverse().map(x=>bline('bArchive:'+x.id,btag('第 '+x.id+' 版'+(v.id===x.id?' · 当前':''),v.id===x.id?'jade':'sub')+'<span class="bBy">'+x.date+'</span>',esc(x.text),esc(x.why))).join('')+bgo('reportB','查看当前报告');
 if(p==='archiveB'||p==='restoreB')return btitle(btag('第 '+a.id+' 版 · '+a.date,'violet'),p==='restoreB'?'以这版为依据恢复？':v.id===a.id?'当前判断':'此前的判断',esc(a.text))+
  bnote(esc(a.why))+bSource(a.proof,true)+(a.id!==v.id?bpaper(btag('当前 · 第 '+v.id+' 版'),esc(v.text))+
  (p==='restoreB'?bnote('恢复将生成第 '+(v.id+1)+' 版，不覆盖历史。')+bactions(bprimary('bRestore','确认恢复'),bbutton('back','取消')):bgo('restoreB','恢复这一版')):bnav('history','查看版本记录'));
 if(p==='upcoming')return btitle(btag('未决问题 · 12 月 31 日','violet'),'每次成功实验究竟用了多少 GPU 小时？','完整周期更短，不能证明单位算力产出更高。')+
  bpaper(btag('还缺哪项证据','amber'),'需要相同质量门槛下的 GPU 总时长、失败运行和最终通过验收的次数。')+
  bnote('到期未收到记录，只能标为待核实。')+bactions(bprimary('bCost',s.watchCost?'取消问题跟踪':'跟踪这个问题'),bgo('researchB','继续查证'));
 if(p==='discovery')return btitle(btag('探索 · 计算手记','azure'),'单个算子的提速能预测交付时间吗？','这篇材料提到了并行度，但测量的是每秒吞吐。它提供了背景，尚不足以改变完整周期的判断。')+bSource(21,true)+bactions(bgo('materialsB','核对其他材料'),bbutton('bLess','少看此类','bQuiet'));
 return ''
}
function pageBodyB(p){
 if(restricted()&&['decision','revision','restoreB','confirmB','keepB','deferB','change'].includes(p))return deniedB();
 if(dossierTabs[p])return themeB(p);
 const view={change:changeB,sourceB,decision:decisionB,revision:revisionB,history:null,doneB,checks:checksB}[p];
 return view?view():otherB(p)
}
function bbScreen(p){
 const prev=state.stack.at(-2);
 const label=prev?.kind==='brain'?(dossierTabs[prev.id]||brainTitles[prev.id]):prev? '返回':tabs[state.tab];
 return topLine(bbutton('back',ic('back',17)+label,'bLink bBack'),device==='phone'?'':'<span class="meta">'+brainTitles[p]+'</span>')+
 `<div class="scroll" id="flow"><div class="content brain">${pageBodyB(p)}</div></div>`
}
function sidebarB(){
 const p=pageB();
 if(!p&&state.tab==='today')return '关注';
 if(['intakeB','receiptB'].includes(p))return '收录';
 if(p==='sourceB')return '关联';
 if(p==='checks'||p==='settingsBrain'||p==='following')return '跟踪';
 if(p==='change'||p==='decision'||p==='revision'||p==='confirmB')return '依据';
 return '研究'
}
function sideB(){
 const s=brain(),p=pageB(),m=sidebarB(),i=s.source;
 let inside='';
 if(m==='收录')inside=bsection('已在书架')+bSource(20)+bSource(21);
 else if(m==='关联')inside=caseID(i)?bpaper(btag(evidenceKinds[i-18],'azure'),relationWhy[i-18])+bsection('涉及的判断')+bline('b:decision',btag('第 '+bv().id+' 版','violet'),'提高并行度能缩短周期吗？')+
 bsection('相关资料')+[18,20,19,21].filter(j=>i!==j).map(j=>bSource(j)).join(''):bnote('当前没有可用的原文。');
 else if(m==='依据')inside=bsection('核对原文')+[18,20,19].map(i=>bSource(i,i!==19)).join('')+bnav('materialsB','研究材料');
 else if(m==='研究')inside=bsection('当前主题')+bline('b:topicB',btag('研究主题','azure'),topicName,'第 '+bv().id+' 版')+
 bsection('研究档案')+row('b:materialsB','','研究材料',String([18,19,20,21,...(s.extras||[])].filter(caseID).length+(s.extras||[]).length))+
 row('b:reportB','','研究报告','第 '+bv().id+' 版')+row('b:history','','版本记录',s.versions.length)+
 bsection('跟踪')+bnav('following',s.tracking?'管理关注':'跟踪已暂停');
 else inside=bsection('我的关注',bnav('following','管理'))+bline('b:topicB',btag('研究主题','azure'),topicName,deferredB()?scheduleB():!s.tracking?'跟踪已暂停':pendingB()?'1 项待复核':'跟踪中')+
 bline('b:upcoming',btag('待查证','violet'),'单位算力产出',s.watchCost?'已跟踪':'12 月 31 日到期')+bsection('来源检查')+bline('b:checks',btag('上次检查 · 07:30','sub'),s.mode==='partial'?'2 / 3 个来源已检查':restricted()?'有来源权限变化':'3 个来源已检查',trackingStatusB())+bnav('settingsBrain','跟踪设置');
 return '<div class="brain bSide">'+inside+'</div>'
}
function brainPageKey(){
 const p=pageB(),s=brain();
 if(!s||state.sheet)return '';
 if(p==='reportB'&&s.reportTab!=='摘要')return s.reportTab==='全文'?'fullB':'insightB';
 if(p==='researchB'&&s.labStep)return s.labStep===1?'clarifyB':'debateB';
 if(p==='researchB'&&s.dialog.length)return 'answerB';
 if(p)return p==='sourceB'?({18:'sourceB',19:'retell',20:'oldPaper',21:'contextB'}[s.source]||p):p;
 if(!current()&&showLab()&&state.tab==='today')return s.mode!=='challenge'?s.mode:reviewedTodayB()?'reviewedB':deferredB()?(onEvidenceB(s.defer)&&!s.tracking?'pausedB':'delayed'):s.seen?'seenB':'today';
 if(!current()&&state.tab==='shelf'&&state.cat==='全部'&&s.caseOnly)return 'caseShelf';
 if(!current()&&showLab()&&state.tab==='review')return 'review';
 return ''
}
function enterB(p,replace=false){
 const s=brain(),r=current();
 if(!brainTitles[p])return;
 if(s.mode==='before'&&!['intakeB','receiptB','sourceB','following','settingsBrain'].includes(p))p='intakeB';
 if(['change','sourceB','decision'].includes(p))s.seen=true;
 if(r?.kind==='brain')r.panel=state.panel;
 if(dossierTabs[pageB()]&&dossierTabs[p])replace=true;
 if(pageB()===p&&p!=='sourceB'){state.open=false;return}
 if(replace)state.stack.pop();
 state.panel='local';
 push('brain',{id:p,docID:p==='sourceB'?s.source:null,recordID:['archiveB','restoreB'].includes(p)?(p==='restoreB'?r.recordID:s.archiveID):null});
 state.pos[routeKey()]=0;
 if(p==='confirmB'||p==='restoreB')current().base=bv().id;
}
function homeBrain(tab='today'){
 if(pageB()&&activeB()!==state.tab)state.stack=[];
 gotoTab(tab,true);state.panel='local';state.pos[routeKey()]=0;
}
function sourceOpenB(i){
 if(!caseID(i)){if(restricted()&&[18,19].includes(i))enterB('change');return}
 const savedSearch=pageB()==='sourceB'&&current().fromSearch;
 brain().source=i;brain().writing=false;
 const wasSearch=state.sheet==='find';
 enterB('sourceB',pageB()==='sourceB'&&!wasSearch);
 if(savedSearch)current().fromSearch=savedSearch;
 if(wasSearch)current().fromSearch={query:state.query,page:state.queryPage,y:$('.sheet')?.scrollTop||0};
 state.read=[i,...state.read.filter(j=>j!==i)]
}
function recordB(text,why,proof){
 const s=brain();
 s.versions.push({id:bv().id+1,date:'12 月 30 日',text,why,proof});
 s.decision='saved';s.record=why;s.mode='challenge';
 homeBrain('review');enterB('doneB')
}
function stateExampleB(v){
 const s=brain();s.mode=v;
 if(v==='revoked'){
  state.docs=state.docs.filter(i=>i!==18&&i!==19);state.read=state.read.filter(i=>state.docs.includes(i));
  state.notes=state.notes.filter(x=>state.docs.includes(x.id));
  for(const list of [state.star,state.later,state.picked]){list.delete(18);list.delete(19)}
  s.dialog=[];s.source=null;s.noteDrafts={};s.note='';s.writing=false
 }
 homeBrain()
}
function answerB(){
 const s=brain(),q=s.draftQuestion.trim(),known=/成本|GPU|耗时|时间|并行|快|节省|返工|排队|验收|实验|交付/i.test(q);
 const cost=/成本|GPU/i.test(q);
 const answer=!known?'离线案例没有足够的材料。问题已留在本轮研究中。':restricted()?'依据目前不可用，无法继续查证。':cost?'现有记录没有披露失败运行的 GPU 小时，无法比较单位算力产出。':(s.measure==='run'?'只看计算阶段，6.0 小时降至 3.9 小时。':'计算节省 2.1 小时，排队、重试与验收却多用 1.7 小时。全程只少了 24 分钟。')+(s.debate?' 反方意见是队列负载不完全相同，结论应限于这组任务。':'');
 s.dialog.unshift({question:q,answer,id:known&&!restricted()?18:null});s.labStep=0;s.draftQuestion=''
}
document.addEventListener('input',e=>{
 if(e.target.dataset.field==='note'&&pageB()==='sourceB')brain().noteDrafts[current().docID]=e.target.value;
 if(e.target.matches('textarea[data-field]')&&['note','keepReason','draft','reason','draftQuestion','frameDraft'].includes(e.target.dataset.field))brain()[e.target.dataset.field]=e.target.value
});
function afterPaintB(message){queueMicrotask(()=>notify(message))}
function brainEvent(op,v,i){
 const s=brain(),p=pageB(),r=current();
 if(!s)return false;
 if(op==='multi'&&state.selectMode)s.picking=false;
 if(['filter','cat','multiFromHome','resetScope'].includes(op))s.caseOnly=false;
 if(op==='cat'&&p&&activeB()!==state.tab)state.stack=[];
 if(['read','resume','origin'].includes(op)&&caseID(i)){sourceOpenB(i);return true}
 if(op==='tab'&&p){
  const owner=activeB();
  if(owner!==state.tab){state.stack=[];state.paths[state.tab]=[]}
  if(v===owner||v===state.tab){s.legacy=false;homeBrain(v);return true}
 }
 if(op==='tab'&&v==='review')s.legacy=false;
 if(op==='tab'&&v==='today')s.legacy=false;
 if(op==='back'&&!state.sheet&&!state.open&&p==='sourceB')s.writing=false;
 if(op==='create'||op==='send'||op==='submitPicked'&&state.picked.size&&!s.picking)s.legacy=true;
 if(op==='submitPicked'&&s.picking&&state.picked.size&&state.pickName===topicName){
  s.extras=[...new Set([...(s.extras||[]),...state.picked].filter(i=>!caseID(i)))];clearSelection();homeBrain('review');enterB('materialsB');return true
 }
 if(op==='w' || /^w[A-Z]/.test(op)){watchAction(op,v);return true}
 switch(op){
 case 'bStart':{
  state.docs=state.docs.filter(i=>![18,19].includes(i));s.mode='before';homeBrain('shelf');enterB('intakeB');break
 }
 case 'bIngest':if(p==='intakeB'){
  state.docs=[18,19,...state.docs.filter(i=>i!==18&&i!==19)];s.mode='challenge';enterB('receiptB',true)
 }break;
 case 'bToday':homeBrain();break;
 case 'bShelf':homeBrain('shelf');state.cat='全部';state.term='';state.page=1;state.scope=defaultScope();s.caseOnly=true;break;
 case 'bOnly':s.caseOnly=!s.caseOnly;state.page=1;state.pos[routeKey()]=0;break;
 case 'b':if(v==='confirmB'&&(!s.draft.trim()||!s.reason.trim())){afterPaintB('请先填写判断和修订理由');return true}enterB(v);break;
 case 'bDoc':sourceOpenB(i);break;
 case 'bState':stateExampleB(v);break;
 case 'bSelect':s.picking=true;act('multiFromHome');state.pickName=topicName;break;
 case 'bLegacy':s.legacy=true;homeBrain('review');break;
 case 'bRetry':if(s.mode==='partial'){s.mode='quiet';homeBrain()}break;
 case 'bSwitch':if(['clarify','debate'].includes(v))s[v]=!s[v];break;
 case 'bTrack':s.tracking=!s.tracking;break;
 case 'bCost':s.watchCost=!s.watchCost;break;
 case 'bLess':s.less=true;homeBrain();break;
 case 'bEdit':if(s.edit&&!s.frameDraft.trim()){afterPaintB('请保留研究框架');break}
  if(!s.edit)s.frameDraft=s.frame;else s.frame=s.frameDraft.trim();s.edit=!s.edit;break;
 case 'bReport':s.reportTab=v;break;
 case 'bAsk':if(!s.draftQuestion.trim()){afterPaintB('先写下一个问题');break}
  s.measure='';s.labStep=s.clarify?1:s.debate?2:0;if(!s.labStep)answerB();break;
 case 'bExample':s.draftQuestion='节省的时间去了哪里？';break;
 case 'bLab':if(s.labStep===1){s.measure=v;if(s.debate){s.labStep=2;break}}answerB();break;
 case 'bEditRev':s.editRev=!s.editRev;break;
 case 'bConfirm':
  if(p==='confirmB'&&!restricted()&&r.base===2&&bv().id===2&&s.draft.trim()&&s.reason.trim())recordB(s.draft.trim(),s.reason.trim(),18);
  break;
 case 'bArchive':if(s.versions.some(x=>x.id===i)){s.archiveID=i;enterB('archiveB')}break;
 case 'bRestore':{
  const a=s.versions.find(x=>x.id===r?.recordID);
  if(p==='restoreB'&&!restricted()&&r.base===bv().id&&a&&a.id!==r.base)recordB(a.text,'从第 '+a.id+' 版恢复，原有版本均已保留。',a.proof);break}
 case 'bKeep':if(!s.keepReason?.trim()){afterPaintB('请写下保留的理由');break}
  if(p==='keepB'&&bv().id===2&&!restricted()){s.record=s.keepReason.trim();s.decision='keep';homeBrain('review');enterB('doneB')}break;
 case 'bDefer':if(p==='deferB')r.choice=v;break;
 case 'bLater':if(p==='deferB'&&bv().id===2&&!restricted()&&s.decision!=='keep'){s.defer=r.choice||s.defer;s.decision='later';homeBrain()}break;
 case 'bTomorrow':s.mode='quiet';homeBrain();break;
 case 'starB':if(caseID(s.source))toggle(state.star,s.source);break;
 case 'bNote':s.note=s.noteDrafts[r.docID]||'';s.writing=!s.writing;break;
 case 'bSaveNote':if(p==='sourceB'&&caseID(r.docID)&&s.writing&&s.noteDrafts[r.docID]?.trim()){state.notes.unshift({id:r.docID,text:s.noteDrafts[r.docID].trim()});delete s.noteDrafts[r.docID];s.note='';s.writing=false}else afterPaintB('请先填写批注');break;
 case 'bPanel':state.panel=v;if(wide())aside=true;else state.open=true;break;
 default:return false
 }
 return true
}
function displayCaseCount(){return [18,19,20,21,...(brain().extras||[])].filter(i=>state.docs.includes(i)).length}
