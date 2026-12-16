// 仅供原型评审的模拟目录。所有生成记录均为虚构。
const groups=['人工智能','芯片与算力','商业与产业','产品设计','科学与社会']
const feeds=new Map()
const names=[
 ['Google DeepMind','Anthropic','The Gradient','Hugging Face','OpenAI','机器之心','量子位','AGI 2050'],
 ['SemiAnalysis','Chips and Cheese','ServeTheHome','芯片设计','AnandTech','Tom’s Hardware'],
 ['36氪','36氪 Pro','42章经','晚点 LatePost','Stratechery','Financial Times'],
 ['Hacker News','Figma','Design Engineering','Smashing Magazine','A List Apart','少数派'],
 ['MIT Technology Review','Nature','Science','Quanta Magazine','WIRED','科学美国人']]
const tags=['模型评测','计算架构','全球市场','交互研究','基础科学']
groups.forEach((g,i)=>{
 for(let j=0;j<30;j++)feeds.set(names[i][j]||tags[i]+'观察 '+String(j+1).padStart(2,'0'),g)
})
let pinned=['Google DeepMind','Anthropic','MIT Technology Review','36氪'],group='',directoryGroup='',topic='',year='',journal='',state='',limit=24
const sourceIndex=[...feeds.keys()].sort((a,b)=>a.localeCompare(b,'zh',{numeric:true}))
const themes=[
 ['注意力机制','Attention','序列长度变化时，注意力计算的内存开销如何变化？'],
 ['训练与推理','Efficient Training','固定算力预算，如何分配训练数据与模型参数？'],
 ['长上下文','Long Context Retrieval','关键信息放在中间时，检索准确率是否下降？'],
 ['多模态','Multimodal Reasoning','图像和语言信息如何共同影响模型判断？'],
 ['智能体','Agent Planning','工具调用失败以后，如何恢复长任务？'],
 ['模型评测','Model Evaluation','如何区分记忆训练数据和真正的推理能力？'],
 ['系统与硬件','Distributed Systems','通信开销会怎样影响集群吞吐量？'],
 ['科学计算','Scientific Computing','如何衡量科学预测在极端条件下的误差？']]
const papers=byKind('论文')
papers.forEach((x,i)=>x.theme=themes[[0,1,2,0][i]][0])
const leads=['Measuring','Revisiting','Scaling','Benchmarking','Understanding','Improving','Evaluating','Rethinking']
const contexts=['under Resource Constraints','with Sparse Signals','in Real-World Workloads','at Scale','with Limited Supervision']
for(let i=4;i<320;i++){
 const [theme,en,zh]=themes[i%8]
 const s=['Chen','Kim','Li','Garcia','Patel','Zhang','Martin','Tanaka','Wang','Lin','Miller'][i%11]+' et al.'
 const t=leads[Math.floor(i/8)%8]+' '+en+' '+contexts[Math.floor(i/64)]
 data.push({id:data.length,kind:'论文',s,t,p:zh,date:String(2026-i%10),extra:['ICML','ICLR','NeurIPS','ACL','TACL','KDD','CVPR'][i%7],theme,fixture:true})
}
const news=[
 ['新一代推理芯片的片上存储','为什么同样的算力，实际吞吐量相差很大？'],
 ['供应链的交付周期','观察设备到货与产能爬坡之间的时间差。'],
 ['从原型走向可用产品','访谈小团队怎样完成第一次可用性测试。'],
 ['一条河流的长期观测','十年的数据怎样改变我们对流域的认识。'],
 ['多模态研究的新问题','将视觉线索与语言推理放在一起评估。']]
let n=0
for(let j=0;j<30;j++)for(const [i,g] of groups.entries()){
 const s=names[i][j]||tags[i]+'观察 '+String(j+1).padStart(2,'0')
 if(byKind('信息').some(x=>x.s===s))continue
 const [title,p]=news[(i+4)%5]
 const x={kind:'信息',s,t:title+' · 第 '+(j+1)+' 期',p,date:'12月'+(14-Math.floor(n/12))+'日',extra:(19-n%12)+':30',id:data.length,fixture:true}
 if(n%3!==0)read.add(x.id)
 data.push(x);n++
}
const norm=s=>s.toLowerCase().normalize('NFKC').replace(/[\s，。？、?：:·\-]/g,'')
const match=(text,q)=>{
 const a=norm(text),b=norm(q)
 if(!b||a.includes(b))return true
 if(q.split(/\s+/).every(t=>a.includes(norm(t))))return true
 if(tab!=='论文'||b.length<4||!/^\p{Script=Han}+$/u.test(b))return false
 const grams=Array.from(b.slice(1),(_,i)=>b.slice(i,i+2))
 return grams.filter(g=>a.includes(g)).length>=Math.ceil(grams.length*.5)
}
function inScope(x){
 if(tab==='信息')return !group||feeds.get(x.s)===group
 if(tab!=='论文')return true
 return (!topic||x.theme===topic)&&(!year||x.date===year)&&(!journal||x.extra===journal)&&(!state||(state==='有笔记'?hasNote(x):state==='已读'?read.has(x.id):!read.has(x.id)))
}
const hasNote=x=>x===papers[2]||x.fixture&&x.kind==='论文'&&x.id%9===0
const more=(items)=>items.length>limit?btn('more','再显示 '+Math.min(24,items.length-limit)+' 篇　·　共 '+items.length+' 篇','more link'):''
const cut=(act,str)=>btn(act,str+icon('关闭',13),'cut')
function newsPage(items,list){
 const count=test=>list.filter(x=>!read.has(x.id)&&test(x)).length
 const railItem=(act,label,on,total)=>btn(act,'<span>'+label+'</span><small>'+total+'</small>',on?'active':'')
 const right='<div class="rail compactRail">'+between('订阅来源',link('catalog','查看全部 '+feeds.size+'　›'))+
 '<div class="between sub"><small>分组</small><small>未读</small></div>'+
 railItem('group:','全部信息',!source&&!group,count(()=>true))+
 groups.map(g=>railItem('group:'+g,g,group===g,count(x=>feeds.get(x.s)===g))).join('')+
 '<div class="between sub"><small>固定来源</small>'+link('catalog','管理')+'</div>'+
 pinned.map(s=>railItem('source:'+s,s,source===s,count(x=>x.s===s))).join('')+'</div>'
 const slice=items.slice(0,limit)
 const scope=(source||group?cut('group:',source||group):'')+(unread?cut('read','仅未读'):'')
 const head='<div class="scope">'+scope+link('catalog','浏览来源')+'</div>'
 const days=[...new Set(slice.map(x=>x.date))]
 const results=days.map(d=>{
  const rows=slice.filter(x=>x.date===d)
  const u=rows.filter(x=>!read.has(x.id)).length
  return '<div class="day">'+between((d==='12月16日'?'今天':d==='12月15日'?'昨天':'')+'<small>'+d+'</small>',u?link('day:'+d,'标为已读 · '+u):'')+rows.map(row).join('')+'</div>'
 }).join('')
 return '<div class="columns news"><div>'+head+(results||empty())+more(items)+'</div>'+right+'</div>'
}
function catalog(){
 directoryGroup=group
 modal('订阅来源　<small>'+feeds.size+' 个</small>','<label class="lookup">'+icon('搜索')+'<input id="lookup" type="search" placeholder="搜索来源名称，例如 DeepMind、36氪" aria-label="搜索来源"></label><div id="segments"></div><div class="between sub"><small id="found"></small><small id="pins"></small></div><div id="results"></div>')
 $('#lookup').oninput=()=>directory(true)
 $('#lookup').onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing)$('#results button')?.click()}
 directory(true);$('#lookup').focus()
}
function directory(reset){
 const q=norm($('#lookup').value)
 const keys=sourceIndex.filter(s=>(!directoryGroup||feeds.get(s)===directoryGroup)&&norm(s).includes(q))
 $('#segments').innerHTML=['',...groups].map(g=>btn('segment:'+g,g||'全部',directoryGroup===g?'active':'')).join('')
 $('#found').textContent=keys.length+' 个来源'
 $('#pins').textContent='已固定 '+pinned.length+' / 5'
 $('#results').innerHTML=keys.map(s=>{
  const on=pinned.includes(s)
  return '<div class="entry">'+btn('source:'+s,'<span>'+s+'</span><small>'+feeds.get(s)+'</small>')+btn('pin:'+s,on?'取消固定':'固定','link')+'</div>'
 }).join('')||'<p class="empty">未找到来源，请换一个关键词或切换分组。</p>'
 if(reset)$('#results').scrollTop=0
}
function empty(){return '<div class="empty">没有符合条件的资料。　'+link('reset','清除筛选')+'</div>'}
const fields={year:'发表年份',journal:'期刊与会议',state:'阅读状态',topic:'研究主题'}
function paperFilters(){
 const papers=byKind('论文')
 const values={year:[...new Set(papers.map(x=>x.date))].sort().reverse(),journal:[...new Set(papers.map(x=>x.extra))].sort(),state:['未读','已读','有笔记'],topic:themes.map(t=>t[0])}
 modal('筛选论文',Object.keys(fields).map(k=>'<label class="filterLine">'+fields[k]+'<select id="f'+k+'"><option value="">全部</option>'+values[k].map(v=>'<option '+(v==={year,journal,state,topic}[k]?'selected':'')+'>'+v+'</option>').join('')+'</select></label>').join('')+'<div class="between sub">'+link('paperClear','重置条件')+btn('apply','应用筛选','apply')+'</div>')
}
function paperPage(items,list){
 const sorted=mode==='年份'?[...items].sort((a,b)=>b.date-a.date):items
 const cuts=Object.entries({topic,year,journal,state}).filter(([,v])=>v).map(([k,v])=>cut('cancelField:'+k,v)).join('')
 const line=between('研究论文　<small>'+items.length+' 篇</small>',link('mode:'+(mode==='年份'?'精选':'年份'),mode==='年份'?'发表年份 ↓':'收录时间 ↓')+link('density',dense?'展开摘要':'紧凑列表'))
 const rows=sorted.slice(0,limit).map((x,i)=>'<div class="paper"><span class="index">'+String(i+1).padStart(2,'0')+'</span><div>'+btn('open:'+x.id,x.t,'paperTitle')+'<div class="meta">'+x.s+'　·　'+x.extra+'　·　'+x.date+(hasNote(x)?'　<span class="annotated">有笔记</span>':'')+'</div>'+(dense?'':'<p class="thesis">'+x.p+'</p>')+'</div>'+plus(x)+'</div>').join('')
 const rail='<div class="rail compactRail"><h3>研究主题</h3>'+['',...themes.map(t=>t[0])].map(t=>btn('topic:'+t,(t||'全部论文')+'<small>'+list.filter(x=>!t||x.theme===t).length+'</small>',topic===t?'active':'')).join('')+'<hr><h3>接着读</h3>'+btn('open:16','<span>Lost in the Middle<br><small>精读笔记　·　关键信息的位置</small></span>','name')+'</div>'
 return '<div class="columns research"><div>'+line+(cuts?'<div class="line cuts">'+cuts+'</div>':'')+'<div class="'+(dense?'dense':'')+'">'+(rows||empty())+'</div>'+more(items)+'</div>'+rail+'</div>'
}
let dense=false
function resetResearch(){group=topic=year=journal=state='';limit=24}

function otherSources(){
 const names=srcs(base()).sort((a,b)=>a.localeCompare(b,'zh',{numeric:true}))
 modal('浏览来源　<small>'+names.length+' 个</small>','<label class="lookup">'+icon('搜索')+'<input type="search" placeholder="搜索来源名称" id="lookup" aria-label="搜索来源"></label><div id="results"></div>')
 function results(){
  const q=norm($('#lookup').value)
  const keys=names.filter(s=>norm(s).includes(q))
  $('#results').innerHTML=(!q?btn('source:','全部来源','option'):'')+(keys.map(s=>btn('source:'+s,(source===s?'✓ ':'')+s,'option')).join('')||'<p class="empty">未找到来源</p>')
  $('#results').scrollTop=0
 }
 $('#lookup').oninput=results
 results();$('#lookup').focus()
}
