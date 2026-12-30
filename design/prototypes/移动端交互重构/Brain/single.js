'use strict';
// 固定的离线样例。与研究资料 18–21、用户新增笔记使用不同的 ID。
const singleShows=[
 {key:'field',name:'工程现场',topic:'工程开发',about:'工程师讲述系统上线前后的具体取舍。'},
 {key:'teams',name:'组织设计课',topic:'公司投资',about:'从团队的日常工作理解组织如何运转。'},
 {key:'outside',name:'评测手记',topic:'人工智能',about:'追踪模型从研究到实际应用的过程。'}
];
const singleExamples=[
 [0,'昨天','系统更快了，为什么用户还在等？','从排队到响应，拆开一次请求经过的五个环节。','我们把计算时间减半，用户等到第一个字的时间却几乎没有变。'],
 [1,'12/24','小团队如何做出大决定','一位产品负责人回顾了团队从会议转向书面讨论的过程。','大家先独立写下判断，再一起看分歧。'],
 [2,'12/20','一份测试集能用多久','团队从失败样本入手，讨论评测集何时失去代表性。','新的错误没有出现在旧测试集中。'],
 [0,'12/16','一次服务中断之后','从第一条告警到系统恢复，记录一次跨团队排查。','第一次报警时，用户已经等了十二分钟。'],
 [0,'刚刚','峰值流量下，队列应该有多长？','从一次流量高峰看排队上限如何影响服务质量。','队列越长，压力转移到下一次请求的可能性就越高。']
];
// 原型仅保留汇总分布，来源、标题、正文均为虚构样例。
const extraSingles=[
 ['产品的边界','产品设计','默认选项怎样影响用户的选择'],
 ['新材料周刊','前沿科技','实验室的配方走向量产'],
 ['城市切片','前沿科技','怎样读懂早高峰的交通数据'],
 ['并行时刻','算力芯片','让显存留给最需要的请求'],
 ['下一家企业','公司投资','估值表之外的经营质量'],
 ['小组访谈','产品设计','访谈中怎样追问反例'],
 ['对话机器','人工智能','给生成式搜索做一次盲评'],
 ['基础软件志','工程开发','一次数据库切换的准备工作'],
 ['资本观察窗','公司投资','从现金流重新看增长'],
 ['芯片笔记','算力芯片','推理加速器的第二条曲线'],
 ['明天的工具','产品设计','从原型到第一批真实用户']
];
for(const [name,topic,title] of extraSingles){
 const n=singleShows.length;
 singleShows.push({key:'series'+n,name,topic,about:'围绕'+topic+'，与实践者讨论一线案例。'});
 singleExamples.push([n,'12/'+(17-n),title,'从一项具体决策开始，梳理备选方案与实际效果。','决定上线之前，团队先约定了如何衡量结果。'])
}
singleExamples.push([1,'11/29','第一次招募远程成员','远程协作如何对齐工作节奏。','我们把每天的会议改成简短的异步留言。'],[1,'10/08','工作交接时要留下什么','如何保存一个决定背后的原因。','把被否决的方案也写下来。'],[2,'25/12/21','当评分标准变了','对同一组输出进行第二次人工评审。','旧结果需要用新标准重新审视。']);
// 26 为待收录单集，27 为待导入 PDF，已收录的其他单集从 28 接续。
const singleIDs=singleExamples.map((_,j)=>22+j+(j>=5?1:0));
const seededSingles=singleIDs.filter(id=>id!==26);
const playlistIDs=new Set(seededSingles.slice(0,11));
const fromPlaylist=i=>playlistIDs.has(i);
const fixtureEpisodes=new Map();
function libraryShape(){
 // 46 档，现有 8 期和 1 期的两档在 articleData 里，补到 10 期和 3 期。
 const totals=[529,382,223,209,152,151,129,98,88,83,80,78,74,73,71,70,69,62,58,53,49,46,38,37,34,34,32,29,28,25,24,20,20,16,15,14,12,12,11,11,6,6,5,4,2,2];
 const ids=[];let pdf=0,text=0;
 for(const i of archiveIDs){
  const category=categoryOf(i);
  if(category==='播客')continue;
  if(category==='论文'&&(hasPaperPDF(i)?++pdf>26:++text>44))continue;
  ids.push(i)
 }
 const audio=[];
 for(let j=0;j<Math.max(...totals);j++)totals.forEach((n,slot)=>{
  if(j>=n)return;
  const id=200000+audio.length;
  fixtureEpisodes.set(id,{slot:slot===44?'studio':slot===45?'slow':slot,number:slot<44?String(n-j):''});
  audio.push(id)
 });
 // 与其他资料交错呈现，不让一种资料占据整页。
 let next=0;
 return ids.flatMap((id,j)=>j%3===0&&next<audio.length?[id,audio[next++]]:[id]).concat(audio.slice(next))
}

const singleShowsById=new Map(singleIDs.map((id,k)=>[id,singleShows[singleExamples[k][0]]]));
const episodeMeta=i=>singleShowsById.get(i);
function episodeFixtures(){
 return singleExamples.map(([k,...fields])=>['播客',singleShows[k].name,...fields])
}
const singleURL='https://example.org/episodes/queue';
const allSingles=()=>state.docs.filter(i=>state.standalone.has(i));
function singleByline(id){
 if(categoryOf(id)!=='播客')return '';
 const m=sourceMeta(id),following=isFollowing(id),direct=state.standalone.has(id);
 const label=fromPlaylist(id)?'零星学习':direct?'单集收录':following?'已订阅':'未订阅';
 const program=state.stack.at(-2)?.kind==='source'&&sourceMeta(state.stack.at(-2).id)?.key===m.key;
 const action=following?program?link('subDetail:'+m.key,'管理订阅'):link('oneShow:'+id,'查看节目','go'):link('oneJoin:'+id,'订阅节目');
 return '<div class="singleByline">'+action+'<span>'+label+(direct&&following?' · 已订阅':'')+'</span></div>'
}
function singlePanel(){
 const s=state,i=s.singleChoice,src=i!=null?sourceMeta(i):null,joined=src&&isFollowing(i);
 if(s.sheet==='oneAdd')return ['收录播客单集',
  '<p class="note">只收录这一期，不会自动订阅。</p><label class="oneField">单集链接<input type="url" id="oneURL" autocomplete="off" spellcheck="false" placeholder="粘贴节目单集或视频链接" value="'+esc(s.singleURL||'')+'"></label>'+
  (s.oneError?'<p class="oneError" role="alert">离线原型不解析外部链接，请使用示例链接。</p>':'')+
  '<div class="oneActions">'+link('oneExample','用示例链接')+B('oneParse','预览单集','btn primary')+'</div>'];
 if(s.sheet==='onePreview'){
  const exists=s.docs.includes(26),t=doc(26);
  return [exists?'这期已在书架':'确认收录',oneInfo(t[1],t[3],t[4])+
   '<p class="note">'+(exists?'保留已有的阅读进度和笔记。':'保存到「播客 / 工程现场」，可按「单集收录」找回。')+'</p>'+
   B(exists?'oneRead:26':'oneAccept',exists?'打开已有单集':'收录这一期','btn primary full')+link('oneAdd','重新选择链接')];
 }
 if(s.sheet==='oneJoin'&&src&&!joined&&s.docs.includes(i)){
  return ['订阅这'+(src.kind==='播客'?'档节目':'个来源')+'？',oneInfo(src.topic,src.name,episodeMeta(i)?.about||'刷新后可以选择要收录的内容。')+
   '<p class="note">书架已有 '+sourceDocs(i).length+' '+subUnit(src.kind)+'，订阅后保留原来的收录方式、笔记和进度。</p>'+
   B('oneConfirm:'+i,'确认订阅','btn primary full')+link('dismiss','暂不订阅')];
 }
 if(s.sheet==='oneDone'&&src){
  const added=s.singleNew;
  return [added?'已收录这一期':'已订阅「'+esc(src.name)+'」',
   '<p class="note">'+(added?esc(doc(i)[3])+'<br>已放入「播客 / '+esc(src.name)+'」。':'在「我的 → 订阅管理」检查更新，已有资料不会重复收录。')+'</p>'+
   B(added?'oneRead:'+i:'oneShow:'+i,added?'阅读这期':'查看'+subObject(src.kind),'btn primary full')+
   link(added?'oneList':'subDetail:'+src.key,added?'查看单集收录':'管理订阅')];
 }
 if(s.sheet==='pdfImport'){
  const exists=s.docs.includes(27);
  return [exists?'论文已在书架':'导入 PDF',oneInfo('PDF · 示例文件',doc(27)[3],exists?'可直接打开已有论文，继续上次阅读。':'独立 PDF 收入论文，阅读原页或切换到文字稿。')+
   '<p class="note">离线演示使用内置样本，不读取设备文件。</p>'+
   B(exists?'pdfOpen:27':'pdfImportAccept',exists?'打开已有 PDF':'导入示例 PDF','btn primary full')];
 }
 return null
}
function oneInfo(tag,title,copy){
 return '<div class="oneInfo"><span>'+esc(tag)+'</span><h3>'+esc(title)+'</h3><p>'+esc(copy)+'</p></div>'
}
function singleAction(op,i){
 const s=state;
 switch(op){
 case 'oneAdd':s.singleURL='';s.oneError=false;s.sheet=op;break;
 case 'oneExample':if(s.sheet!=='oneAdd')return;s.singleURL=singleURL;s.oneError=false;s.sheet='onePreview';break;
 case 'oneParse':{
  if(s.sheet!=='oneAdd')return;
  const url=$('#oneURL')?.value.trim();
  if(url!==singleURL){s.singleURL=url;s.oneError=true;break}
  s.singleURL=url;
  s.sheet='onePreview';break
 }
 case 'oneAccept':
  if(s.sheet!=='onePreview'||s.docs.includes(26))return;
  s.docs.unshift(26);s.standalone.add(26);s.pending=s.pending.filter(j=>j!==26);s.singleNew=true;s.singleChoice=26;s.sheet='oneDone';break;
 case 'oneList':act('cat:播客');act('podScope:single');break;
 case 'oneRead':if(!episodeMeta(i)||!s.docs.includes(i))return;see(i);break;
 case 'oneJoin':
  if(!s.docs.includes(i)||!sourceMeta(i)||isFollowing(i))return;
  s.singleChoice=i;s.sheet='oneJoin';break;
 case 'oneConfirm':
  if(s.sheet!=='oneJoin'||s.singleChoice!==i||!s.docs.includes(i)||!registerSource(s,i))return;
  s.stopped.delete(sourceMeta(i).key);s.singleNew=false;s.sheet='oneDone';break;
 case 'oneShow':
  if(!s.docs.includes(i)||!sourceMeta(i))return;
  if(current()?.kind==='source'&&sourceMeta(current().id)?.key===sourceMeta(i).key){s.sheet='';return}
  act('cat:'+categoryOf(i));act('source:'+i);break;
 }
}
function pdfLink(i){
 if(!hasPaperPDF(i))return '';
 return B('pdfOpen:'+i,'<span class="formatMark">PDF</span><span>'+esc(paperLabel(i).replace(/^PDF\s*·\s*/,''))+'</span><strong>查看原页 '+ic('go',14)+'</strong>','paperOpen')
}

