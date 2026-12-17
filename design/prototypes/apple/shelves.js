const $=s=>document.querySelector(s)
const icon=(name,w=18)=>`<svg width="${w}" height="${w}" viewBox="0 0 24 24" aria-hidden="true" fill="${name==='spark'?'currentColor':'none'}" stroke="${name==='spark'?'none':'currentColor'}" stroke-width="1.65" stroke-linejoin="round" stroke-linecap="round"><path d="${SparkDesign.paths[name]}"/></svg>`
const btn=(doit,text,cls='',label='')=>`<button data-do="${doit}" class="${cls}" ${label?'aria-label="'+label+'" title="'+label+'"':''}>${text}</button>`
const tabs=['全部','剪藏','随手记','播客','会议','论文','信息','简报']
const shows=['声东击西','硅谷 101','知行小酒馆','科技早知道','忽左忽右','无人知晓']
const colors=['#224967','#b64932','#27564d','#554d79','#e1b865','#323437']
function art(i,size){
 if(i>=6)return mediaArt(i,size)
 const fg=['#ffd49a','#fff2da','#ffdfa2','#e1d9ff','#392e26','#f0bb97'][i]
 const repeat=(n,fn)=>Array.from({length:n},(_,j)=>fn(j)).join('')
 const forms=[
 repeat(28,j=>`<ellipse cx="${12+j*3}" cy="111" rx="25" ry="${14+Math.sin(j*.28)*13+j*.8}" transform="rotate(-30 ${12+j*3} 111)"/>`),
 repeat(14,j=>`<path d="M-6 ${145-j*4}l52 -36 33 15 75 -61"/>`),
 repeat(12,j=>`<circle cx="${71+j*3}" cy="122" r="${52-j*4}"/>`),
 repeat(17,j=>`<path d="M-5 ${145-j*3} Q 45 ${42+j*4} 87 106 T160 ${64+j*4}"/>`),
 repeat(15,j=>`<rect x="32" y="78" width="85" height="85" transform="rotate(${j*5} 74 120)"/>`),
 repeat(22,j=>`<path d="M ${j*7} 161 Q 55 123 78 116 T ${80+j*5} 58"/>`)]
 return `<svg class="art" width="${size}" viewBox="0 0 150 150" aria-hidden="true"><rect width="150" height="150" fill="${colors[i]}"/><g stroke="${fg}" fill="none" stroke-width="1.2">${forms[i]}</g><text x="13" y="37" fill="${fg}" font-weight="700" font-size="${i===3?22:26}">${shows[i]}</text><text x="15" y="56" fill="${fg}" font-size="8" letter-spacing="1.6">${['EAST WEST','SILICON VALLEY','TAVERN','TECH EARLY','HISTORY','BEYOND'][i]}</text></svg>`
}
const data=[]
function add(kind,rows){rows.forEach(([s,t,p,date,extra=''])=>data.push({id:data.length,kind,s,t,p,date,extra}))}
add('播客',[
[shows[1],'芯片之后，谁在为 AI 建电厂？','从一座数据中心的选址说起，聊聊电力、冷却和下一代算力的成本。','12月16日','68'],
[shows[0],'新闻消失之后，我们如何理解世界','从地方报纸的衰落，谈到人们对身边公共事务的感知。','12月16日','54'],
[shows[2],'什么样的工作，值得做十年？','一次关于复利、职业选择和长期主义的对谈。','12月15日','72'],
[shows[3],'当智能体开始使用你的电脑','从一次真实的交互出发，讨论软件的新入口和权限边界。','12月15日','43'],
[shows[4],'大西洋两岸的出版往事','一封来自伦敦的信，和二十世纪图书贸易的变迁。','12月14日','86'],
[shows[5],'留一点时间，给没有目的的阅读','读书笔记如何成为长期记忆，又如何保留意外发现。','12月13日','48'],
[shows[1],'一台光刻机的漫长旅程','精密制造背后的供应网络。','12月12日','64']])
add('信息',[
['Google DeepMind','让模型学会验证自己的推理','研究团队把验证过程放进训练循环，比较不同推理预算下的可靠性。','12月16日','11:42'],
['Anthropic','长时间运行的智能体，如何交接上下文？','将任务拆分为可验证的步骤，让下一轮会话从清晰的断点开始。','12月16日','10:18'],
['MIT Technology Review','数据中心的新瓶颈，从芯片转向电网','供电排期、变压器交付和用水需求，正在改变新机房的选址。','12月16日','09:05'],
['The Gradient','为什么更长的上下文依然会忘记重点','一项对照实验重新考察检索位置与答案质量的关系。','12月16日','07:30'],
['Google DeepMind','从天气预测到电力调度','更细的时间分辨率，能否帮助电网消纳不稳定的风电？','12月15日','19:24'],
['Anthropic','在可解释性研究中寻找因果关系','从观察神经元响应到主动干预模型内部表征。','12月15日','15:06'],
['Hacker News','小团队如何维护一套开源工具','社区对维护成本、版本承诺和贡献流程的讨论。','12月15日','11:09']])
add('论文',[
['Vaswani et al.','Attention Is All You Need','用自注意力替代循环结构，让序列建模可以并行计算。','2017','NeurIPS'],
['Hoffmann et al.','Training Compute-Optimal Large Language Models','给定计算预算，应该把资源分配给更多参数，还是更多训练数据？','2022','NeurIPS'],
['Liu et al.','Lost in the Middle: How Language Models Use Long Contexts','关键信息在文本中的位置，会显著影响模型检索结果。','2024','TACL'],
['Dao et al.','FlashAttention: Fast and Memory-Efficient Exact Attention with IO-Awareness','减少高带宽内存与片上缓存之间的数据移动。','2022','NeurIPS']])
add('会议',['OCP Global Summit','All-In Liquidity','Agentic AI Summit','AI Ascent','All-In Davos','OCP APAC','Frontier & Pioneer','YC Startup School'].map((s,i)=>[s,['从机柜到电网','流动性的下一个周期','智能体的可靠性','模型与产品之间','欧洲的算力投资','开放硬件的区域协作','科学发现的新工具','如何找到第一批用户'][i],'主题演讲与讨论记录。','2026']))
add('剪藏',[
['Shopify Design','The New Full-Stack Designer','产品设计师怎样把一个想法带到可运行的界面。','12月16日'],
['The Atlantic','那些没有被算法推荐的书','书店里偶然发生的相遇，如何塑造阅读选择。','12月15日'],
['GitHub','从静态页面到可编排的影像','用 HTML、CSS 和 JavaScript 组织一段可重复的画面。','12月14日']])
add('随手记',[
['研究问题','算力的价格与使用量','每次推理更便宜之后，人们会把省下来的钱用在更复杂的问题上吗？下一步找同一业务的调用量。','12月16日'],
['阅读笔记','怎样才算读完一本书','隔一段时间，还能把书里的一个判断用在新问题上。','12月15日'],
['研究问题','基础设施','看数据中心的建设周期，别忘了分开记录获批容量和实际接电容量。','12月12日']])
add('简报',[
['今日简报','电网接入，成为算力扩张的另一道门槛','把供电、散热和推理需求放在一起看。','12月16日'],
['昨日简报','智能体开始接手长任务','从上下文交接到工具验证。','12月15日'],
['每日简报','开源项目的可持续维护','维护者的时间也是项目成本的一部分。','12月14日']])
add('报告',[
['研究报告','推理成本下降，意味着耗电减少吗？','比较单次推理能耗、任务复杂度和请求总量。','12月16日','草稿'],
['阅读复盘','长上下文的可靠性边界','比较不同任务中的位置偏差与检索表现。','12月13日','已完成'],
['研究报告','小团队如何构建自己的研究工具','从采集到阅读，再到可追溯的判断。','12月10日','已完成']])
const stars=new Set([1,7,14]), later=new Set([3,10]), read=new Set([8,11,15]), picked=new Set()
let tab='播客',source='',unread=false,mode='精选',recent=[],episode=0,timer,playing=false
const elapsed=[1540,0,0,0,0,0,0]
const time=n=>Math.floor(n/60)+':'+String(n%60).padStart(2,'0')
const srcs=list=>[...new Set(list.map(x=>x.s))]
const byKind=k=>data.filter(x=>x.kind===k)
function base(){
 if(tab==='全部')return [...data].sort((a,b)=>Number(b.date.includes('月'))-Number(a.date.includes('月'))||b.date.localeCompare(a.date,'zh',{numeric:true}))
 if(tab==='星标'||tab==='稍后再读'||tab==='复盘')return [...(tab==='星标'?stars:tab==='复盘'?picked:later)].map(i=>data[i])
 if(tab==='最近阅读')return recent.map(i=>data[i])
 if(tab==='今天')return data.filter(x=>x.date==='12月16日')
 if(tab==="播客")return byKind(tab).sort((a,b)=>a.age-b.age)
 if(tab==="会议")return [...editions.values()].flat()
 return byKind(tab)
}
const link=(act,t)=>btn(act,t,'link')
const plus=x=>btn('pick:'+x.id,picked.has(x.id)?'✓':icon('收录',16),'add '+(picked.has(x.id)?'active':''),picked.has(x.id)?'移出复盘':'加入复盘')
function row(x){
 const pod=tab==='播客',info=tab==='信息'
 const badge=pod?art(shows.indexOf(x.s),47):info?'<span class="dot"></span>':''
 let desc=pod?x.s+'　·　'+x.extra+' 分钟　·　'+x.p:info?x.s+'　·　'+x.p:x.p
 const stamp=info?x.extra:x.date
 if(!pod&&!info&&tab!=='简报')desc=x.kind+'　·　'+x.s+'　·　'+x.p
 return '<div class="row '+(read.has(x.id)?'read':'')+'">'+btn('open:'+x.id,badge+'<div class="copy"><b>'+x.t+'</b><p>'+desc+'</p></div><time>'+stamp+'</time>')+plus(x)+'</div>'
}
function sidebar(){
 const item=(name,act=name,svg=name)=>btn('tab:'+act,icon(svg)+name,(tab===act||act==='全部'&&tabs.includes(tab)&&!['星标','稍后再读','报告','随手记'].includes(tab))?'active':'')
 $('#side').innerHTML='<div class="traffic"></div><div class="brand">'+icon('spark',26)+'Spark</div>'+item('今天')+item('书架','全部')+item('复盘')+'<div class="cap">个人收藏</div>'+item('稍后再读')+item('星标')+item('我的笔记','随手记')+item('最近阅读','最近阅读','复盘')+item('报告')+'<div class="cap">资料来源</div>'+btn('sources',icon('本机文件夹')+'浏览来源')+'<div class="grow"></div>'+btn('theme',icon('我的')+'外观设置')
}
function player(){
 const x=data[episode],v=elapsed[episode]
 return '<div class="feature">'+btn('open:'+x.id,art(shows.indexOf(x.s),'clamp(128px,12vw,184px)'),'','打开单集')+'<div><small>'+x.s+'　·　'+x.date+'</small><h2>'+btn('open:'+x.id,x.t)+'</h2><p>'+x.p+'</p><div class="line playline">'+btn('play',playing?'Ⅱ':'▶','play',playing?'暂停演示':'模拟播放')+'<small id="pos">'+time(v)+'</small><input aria-label="模拟收听进度" id="seek" class="track" type="range" min="0" max="'+(+x.extra*60)+'" value="'+v+'"><small>'+time(+x.extra*60)+'</small>'+link('open:'+x.id,'读文稿')+'</div></div></div>'
}
function rail(list){
 const sources=srcs(list)
 if(sources.length>8)return '<div class="rail">'+between('资料来源',link('sources','浏览全部 '+sources.length))+'</div>'
 return '<div class="rail"><h3>'+(tab==='信息'?'订阅来源':'按来源浏览')+'</h3>'+['',...sources].map(s=>btn('source:'+s,(s||'全部来源')+'<small>'+list.filter(x=>!s||x.s===s).length+'</small>',source===s?'active':'')).join('')+'<hr><h3>本次复盘　'+picked.size+'</h3>'+(picked.size?[...picked].map(i=>btn('open:'+i,data[i].t)).join(''):'<p>点资料右侧的 ＋，把它加入复盘。</p>')+'</div>'
}
const between=(title,tools='')=>'<div class="between heading"><h2>'+title+'</h2><div class="line">'+tools+'</div></div>'
function display(items,list){
 if(tab==='播客')return podcastPage(items)
 if(tab==='会议')return conferencePage(items)
 if(tab==='信息')return newsPage(items,list)
 if(tab==='论文')return paperPage(items,list)
 const rows=items.slice(0,limit).map(row).join('')||'<div class="empty">没有匹配的资料。　'+link('reset','清除筛选')+'</div>'
 const col=(left,right=rail(list))=>'<div class="columns"><div>'+left+'</div>'+right+'</div>'
 if(tab==='简报')return col(between('十二月　<small>2026</small>')+(items.map(x=>'<div class="note"><div class="line"><span class="topic">'+x.date+'</span><small>'+x.s+'</small></div><div class="between"><div><h2 style="margin-top:10px">'+btn('open:'+x.id,x.t)+'</h2><p>'+x.p+'</p></div>'+plus(x)+'</div></div>').join('')||rows),'<div class="rail"><h3>按日浏览</h3>'+list.map(x=>btn('open:'+x.id,x.date+'　'+x.s)).join('')+'</div>')
 if(['随手记','报告','剪藏'].includes(tab))return col(between(tab+'　<small>'+items.length+' 篇</small>')+(items.map(x=>'<div class="note"><div class="between"><small>'+x.s+'　·　'+x.date+'</small><small>'+x.extra+'</small></div><h2 style="margin-top:10px">'+btn('open:'+x.id,x.t)+'</h2><div class="between"><p>'+x.p+'</p>'+plus(x)+'</div></div>').join('')||rows))
 if(tab==='复盘'&&!items.length)return '<div class="empty">还没有选材。　'+link('tab:全部','回书架选材')+'</div>'
 return col(between(source||tab+'　<small>'+items.length+' 篇</small>',source?link('source:','返回全部'):'')+rows+more(items),tab==='全部'?'<div class="rail"><h3>按内容浏览</h3>'+tabs.slice(1).map(t=>btn('tab:'+t,t+'<small>'+byKind(t).length+'</small>')).join('')+'</div>':rail(list))
}
let visible=[]
function draw(){
 sidebar()
 $('h1').textContent=tab==='全部'?'书架':tab
 $('#crumb').innerHTML=icon(['今天','复盘'].includes(tab)?tab:'书架')+(['今天','复盘'].includes(tab)?tab:'书架')
 $('#basket').innerHTML=icon('spark')+'本次复盘　'+picked.size
 $('#tabs').innerHTML=tabs.map(t=>btn('tab:'+t,t,tab===t?'active':'')).join('')
 $('#filter').innerHTML=icon('设置')+(unread?'仅未读':(source||group||topic||state||year||journal||editionYear||family||mediaGroup)?'已筛选':'筛选')
 $('#find input').placeholder=tab==='会议'?'搜索会议、年份、演讲或嘉宾':tab==='播客'?'搜索节目、单集或嘉宾':tab==='论文'?'搜索论文、作者、年份或研究问题':'搜索标题、正文或关键词'
 const q=$('input').value.toLowerCase().trim(),list=base()
 visible=list.filter(x=>['会议','播客'].includes(tab)?mediaMatch(x,q):inScope(x)&&(!source||x.s===source)&&(!unread||!read.has(x.id))&&match([x.kind,x.t,x.s,x.p,x.extra,x.date,x.theme].join(' '),q))
 $('#body').innerHTML=display(visible,list)
 $('#tabs .active')?.scrollIntoView({block:'nearest',inline:'nearest'})
}
const dlg=$('dialog')
function modal(title,body){
 $('#sheet').innerHTML='<div class="between"><h2>'+title+'</h2>'+btn('close',icon('关闭'),'round','关闭')+'</div>'+body
 if(!dlg.open)dlg.showModal()
}
function detail(x){
 read.add(x.id);recent=[x.id,...recent.filter(i=>i!==x.id)]
 const flag=(k,set,title)=>btn(k+':'+x.id,(set.has(x.id)?'✓ ':'')+title,set.has(x.id)?'active':'')
 modal(x.kind+'　<small>'+x.s+'　·　'+x.date+'</small>','<article><h2>'+x.t+'</h2><p>'+x.p+'</p>'+(x.kind==='论文'&&hasNote(x)?'<h3 style="margin-top:20px">精读笔记</h3><p>'+(x===papers[2]?'<mark>关键信息的位置</mark>会改变同一模型的表现。比较长文本时，要把检索位置也记录下来。':'需要对比实验中的控制变量，再检验这个结论。')+'</p>':'')+(x.kind==='播客'?'<h3 style="margin-top:20px">文稿节选</h3>'+[0,365,1540].filter(v=>v<Number(x.extra)*60).map((v,i)=>'<p>'+link('seek:'+x.id+','+v,time(v))+'　'+(i===0?'这一期，我们从一个具体问题聊起。':i===1?x.p:'换一个角度看，这件事的长期影响可能更大。')+'</p>').join(''):'')+'</article><div class="actions">'+flag('star',stars,'星标')+flag('later',later,'稍后再读')+flag('pick',picked,'本次复盘')+'<small>示例资料</small></div>')
}
function clear(){resetMedia();resetResearch();source='';unread=false;mode='精选';$('input').value=''}
function route(){
 const val=decodeURIComponent(location.hash.slice(1))
 tab=[...tabs,'星标','稍后再读','报告','最近阅读','复盘','今天'].includes(val)?val:'播客'
 stop();clear();draw();$('#scroll').scrollTop=0
}
function toggle(set,i){if(set.has(i))set.delete(i);else set.add(i)}
function stop(){clearInterval(timer);playing=false}
function updateTime(){
 if($('#seek')){$('#seek').value=elapsed[episode];$('#pos').textContent=time(elapsed[episode])}
}
function play(){
 if(playing){stop();return}
 const i=episode,limit=Number(data[i].extra)*60
 if(elapsed[i]>=limit)elapsed[i]=0
 playing=true
 timer=setInterval(()=>{elapsed[i]++;updateTime();if(elapsed[i]>=limit){stop();draw()}},1000)
}
document.addEventListener('click',e=>{
 const b=e.target.closest('[data-do]');if(!b)return
 const [act,v]=b.dataset.do.split(':'),i=Number(v)
 if(act==='fix')return fixShow(i)
 if(act==='segment'){directoryGroup=v;directory(true);return}
 if(act==='pin'){
  if(pinned.includes(v))pinned=pinned.filter(s=>s!==v)
  else if(pinned.length<5)pinned.push(v)
  else {$('#pins').textContent='已固定 5 个，请先取消一个';return}
  directory(false);draw();return
 }
 const wasOpen=dlg.open
 if(wasOpen)dlg.close()
 switch(act){
 case 'manageShows':return showManagement()
 case 'show':drill(shows[i]);break
 case 'edition':drill(data[i].edition);break
 case 'switchEdition':source=data[i].edition;$('input').value='';break
 case 'allInSource':$('input').value='';unread=false;break
 case 'mediaBack':return returnShelf()
 case 'resume':clear();break
 case 'channel':clear();mediaGroup=v;break
 case 'view':source='';backState=null;mediaView=v;break
 case 'side':$('#side').hidden=!$('#side').hidden;return
 case 'review':case 'tab':stop();if((v||'复盘')===tab){clear();break}location.hash=v||'复盘';return
 case 'theme':return modal('外观设置',['云舞白 · 强调蓝','云舞白 · 松绿','深色 · 强调蓝','深色 · 松绿'].map((s,j)=>btn('color:'+j,s,'option')).join(''))
 case 'color':document.body.classList.toggle('dark',i>1);document.body.dataset.theme=i%2?'green':'blue';return
 case 'catalog':return catalog()
 case 'group':group=v;source='';break
 case 'day':visible.slice(0,limit).filter(x=>x.date===v).forEach(x=>read.add(x.id));draw();return
 case 'more':limit+=24;draw();return
 case 'density':dense=!dense;draw();return
 case 'topic':topic=v;source='';break
 case 'apply':year=$('#fyear').value;journal=$('#fjournal').value;state=$('#fstate').value;topic=$('#ftopic').value;break
 case 'paperClear':resetResearch();source='';break
 case 'cancelField':if(v==='topic')topic='';if(v==='state')state='';if(v==='year')year='';if(v==='journal')journal='';break
 case 'filter':if(tab==='论文')return paperFilters();return modal('筛选'+tab,btn('read',(unread?'✓ ':'')+'仅看未读','option')+btn('sources','选择来源','option')+btn('reset','清除筛选','option'))
 case 'sources':if(tab==='播客'||tab==='会议'){source='';backState=null;mediaView=tab==='播客'?'节目':'目录';break}if(tab==='信息')return catalog();if(tab==='论文')return paperFilters();return otherSources()
 case 'reset':clear();break
 case 'read':unread=!unread;break
 case 'source':group='';source=v;mode='精选';if(tab==='播客')stop();break
 case 'open':return detail(data[i])
 case 'close':draw();return
 case 'star':case 'later':case 'pick':toggle(act==='pick'?picked:act==='star'?stars:later,i);draw();if(wasOpen)detail(data[i]);return
 case 'listen':stop();episode=i;clear();play();break
 case 'play':play();draw();return
 case 'seek':{const [id,pos]=v.split(',').map(Number);stop();episode=id;elapsed[id]=pos;clear();if(tab!=='播客')location.hash='播客';break}
 case 'mode':mode=v;if(tab==='播客')stop();break
 case 'query':clear();$('input').value=v;break
 }
 limit=24;draw();$('#scroll').scrollTop=0
})
$('input').oninput=()=>{limit=24;draw();$('#scroll').scrollTop=0}
document.oninput=e=>{if(e.target.id==='seek'){elapsed[episode]=Number(e.target.value);updateTime()}}
document.onkeydown=e=>{if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'&&!dlg.open){e.preventDefault();$('input').focus()}}
dlg.oncancel=draw
window.onhashchange=route
$('[data-do=side]').innerHTML=icon('侧栏')
$('[data-do=theme]').innerHTML=icon('设置')
$('#find').insertAdjacentHTML('afterbegin',icon('搜索'))
