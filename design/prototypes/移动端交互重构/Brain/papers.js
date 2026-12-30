'use strict';
// 示例文献有独立的资料 ID。文字稿和 PDF 共用资料记录，页码单独保存。
const paperSeed=()=>({filter:'all',pages:{}});
function hasPaperPDF(i){
 return [2,18,27].includes(i)||Number.isInteger(i)&&i>=archiveFirst&&categoryOf(i)==='论文'&&i%3!==1
}
const pageNames=['摘要与问题','样本与方法','结果与图表','讨论与局限'];
function paperLabel(i){
 if(!hasPaperPDF(i))return '仅文字';
 const page=state.papers.pages[i];
 return 'PDF · '+pageNames.length+' 页'+(page?' · 读到第 '+page+' 页':'')
}
function paperBar(){
 const all=matchingDocs(state.scope,state.term,true),n=all.filter(hasPaperPDF).length;
 const num=x=>x>999?digits(x):x;
 const choice=(key,name,total)=>B('pdfFilter:'+key,name+'<span>'+num(total)+'</span>','formatChoice','筛选'+name+'，'+total+'篇','aria-pressed="'+(state.papers.filter===key)+'"');
 return '<div class="paperBar"><div role="group" aria-label="按格式筛选论文">'+choice('all','全部',all.length)+choice('pdf','有 PDF',n)+choice('text','仅文字',all.length-n)+'</div>'+B('pdfImport',ic('add',15)+'<span>导入</span>','link','导入论文 PDF')+'</div>'
}
function paperAction(op,v,i){
 const s=state,r=current(),p=s.papers;
 if(op==='pdfFilter'){
  if(s.cat!=='论文'||!['all','pdf','text'].includes(v)||p.filter===v)return;
  p.filter=v;s.page=1;s.pos[routeKey()]=0;return
 }
 if(op==='pdfOpen'){
  if(!s.docs.includes(i)||!hasPaperPDF(i))return;
  if(r?.kind==='pdf'&&r.id===i){s.sheet='';return}
  // 从文字切回已打开的原页，复用原来的一层。
  const prev=s.stack.at(-2);
  if(prev?.kind==='pdf'&&prev.id===i&&(isRead()||pageB()==='sourceB')){
   s.stack.pop();s.sheet='';s.panel=prev.panel||'local';return
  }
  if(r)r.panel=s.panel;
  const page=p.pages[i]||1;
  p.pages[i]=page;s.read=[i,...s.read.filter(x=>x!==i)];
  push('pdf',{id:i,page});s.panel='local';return
 }
 if(r?.kind!=='pdf')return;
 if(op==='pdfPage'&&Number.isInteger(i)&&i>=1&&i<=pageNames.length){
  s.open=false;if(r.page!==i){r.page=i;p.pages[r.id]=i;s.pos[routeKey()]=0}
 }else if(op==='pdfText'){
  const prev=s.stack.at(-2);
  const back=prev&&(prev.kind==='reader'&&prev.id===r.id||prev.kind==='brain'&&prev.id==='sourceB'&&prev.docID===r.id);
  s.open=false;r.panel=s.panel;act(back?'back':'read:'+r.id)
 }
}
function paperIndex(i){
 const page=current().page;
 return '<div class="pdfIndex"><h3>'+esc(doc(i)[3])+'</h3><div class="meta">'+esc(doc(i)[1])+' · '+pageNames.length+' 页</div>'+
  pageNames.map((name,j)=>B('pdfPage:'+(j+1),'<span>0'+(j+1)+'</span>'+name,'pdfSection','第 '+(j+1)+' 页，'+name,j+1===page?'aria-current="page"':'')).join('')+'</div>'
}
function pageMaterial(i,page){
 const [,src,,title,summary,quote]=doc(i);
 const experiment=i===18,software=i===2,queue=i===27;
 const abstract=[summary,quote];
 const chart=experiment?['不同计时范围内的平均用时（小时）',['计算 · 原方案',6],['计算 · 新方案',3.9],['全程 · 原方案',10],['全程 · 新方案',9.6]]:
 software?['每周回归测试工时（小时）',['甲组 · 原流程',8],['甲组 · 新流程',12],['乙组 · 原流程',10],['乙组 · 新流程',14]]:queue?['请求耗时分布（毫秒）',['短队列 · 等待',12],['短队列 · 计算',36],['长队列 · 等待',48],['长队列 · 计算',30]]:null;
 const method=experiment?'将 20 组任务一一配对，验收标准保持相同。时间从提交任务起算，到最终验收通过为止。另行记录每组任务实际使用的计算时间。':
 software?'在三个项目中记录开发与测试工时。保持交付标准和回归用例不变，比较引入代码生成工具前后的验证负担。':
 queue?'在相同吞吐量下，逐一记录请求到达、开始执行和首字返回的时刻。改变批量上限，观察等待时间的分布。':'将同一问题在不同条件下的记录分组。保留原始观察，逐组比较样本的选择标准和测量范围。';
 const limit=experiment?'计算时长减少 35%，全程只缩短 4%。差值来自排队、失败重试与验收。不同负载下，等待时间的占比仍需分别核对。':
 software?'项目的开发规模和代码质量会影响回归测试。仅根据开发耗时无法判断完整交付周期是否缩短。':
 queue?'批量增大后，单位计算时间下降，首字等待却可能延长。实际部署应分别记录峰值与平稳时段。':'本次结果仅覆盖已观察的样本。应用到新的环境前，应先检查测量条件和未纳入的因素。';
 const paragraphs=a=>a.map(t=>'<p>'+esc(t)+'</p>').join('');
 const heading=t=>'<h2>'+t+'</h2>';
 const graph=()=>{
  if(!chart)return heading('观察记录')+paragraphs([quote,summary]);
  const rows=chart.slice(1),max=Math.max(...rows.map(x=>x[1]));
  return '<figure>'+rows.map(([name,x])=>'<div><label>'+name+'</label><i style="width:'+Math.round(x*100/max)+'%"></i><b>'+x+'</b></div>').join('')+'<figcaption>图 1　'+chart[0]+'</figcaption></figure>'
 };
 const contents=[
  '<h1>'+esc(title)+'</h1><div class="pdfAuthor">'+esc(src)+'</div>'+heading('摘要')+paragraphs(abstract)+heading('研究范围')+paragraphs([method]),
  heading('01　样本与方法')+paragraphs([method])+heading('比较条件')+paragraphs([summary,'为减少测量偏差，所有记录均按相同口径整理。未完整记录的数据单独保留，不用于计算均值。']),
  heading('02　结果与图表')+paragraphs([quote])+graph()+paragraphs([limit]),
  heading('03　讨论与局限')+paragraphs([limit])+heading('进一步的问题')+paragraphs(['当样本规模和观察周期同时改变，结论是否仍然成立？下一步需要记录原始条件和异常值，分别复查各组结果。'])
 ];
 return '<article class="pdfSheet" aria-label="第 '+page+' 页"><header><span>'+esc(src)+'</span><span>示例论文　/　2026</span></header>'+contents[page-1]+'<footer>'+page+'</footer></article>'
}
function paperView(i){
 const page=current().page;
 const turn=(n,k,label)=>B('pdfPage:'+n,ic(k,17),'ico',label,n<1||n>pageNames.length?'disabled':'');
 const index=B('panelOpen:目录',ic('toc',17)+'目录','link','打开 PDF 目录');
 return '<div class="pdfTools">'+(wide()&&showSide()&&localPanel()==='目录'?'<span class="ellipsis">'+pageNames[page-1]+'</span>':index)+
  '<div>'+turn(page-1,'back','上一页')+'<span aria-live="polite">'+page+' / '+pageNames.length+'</span>'+turn(page+1,'go','下一页')+'</div>'+
  B('pdfText','文字稿','link','查看这篇论文的文字稿')+'</div><div id="flow" class="scroll pdfScroll">'+pageMaterial(i,page)+'</div>'
}

