// 规模评审样例，仅在本地构造，不代表真实节目、嘉宾或会议日程。
const channels=['科技','商业','人文','社会','科学','设计']
const namesByChannel=[
 '硅谷 101|科技早知道|极客之声|机器之心|代码之外|算法来信|芯片现场|算力十年|新硬件|智能边界|系统漫游|工程手记',
 '知行小酒馆|无人知晓|商业有声|投资笔记|价值之间|创业手册|产业地图|市场温度|财报之外|公司研究|全球生意|长期视角',
 '忽左忽右|纸上时间|思想漫游|古典现场|出版往事|文字之间|无声电影|叙事研究|艺术长廊|书房来客|文学散步|阅读笔记',
 '声东击西|城市切片|新闻之后|地方时间|公共空间|社会观察|街道档案|远方来信|教育现场|人间问答|文化地理|普通一天',
 '宇宙来信|科学逸事|天文时刻|物理世界|实验室外|深海探索|生命地图|自然年鉴|数学故事|气候前沿|微观视野|进化笔记',
 '设计之外|界面手记|视觉档案|产品现场|建筑漫步|字体之间|设计方法|工艺日记|交互研究|色彩实验|空间故事|造物现场'
]
const subjects=[
 '推理算力|数据中心|端侧模型|芯片制造|上下文窗口|软件工程|智能体|开源生态|云计算|网络架构|开发工具|自动驾驶',
 '风险投资|企业估值|产业周期|消费品牌|长期投资|全球贸易|平台经济|资产配置|创业团队|组织成长|公司治理|市场竞争',
 '现代小说|城市记忆|公共图书馆|文学翻译|博物馆|电影叙事|音乐史|当代艺术|独立出版|历史写作|哲学教育|文物保护',
 '社区治理|公共交通|教育资源|地方新闻|跨城通勤|家庭结构|远程工作|人口流动|城市更新|公益组织|社区服务|乡村生活',
 '引力波|量子计算|生命演化|空间望远镜|深海生态|气候模型|数学证明|材料科学|脑科学|行星探索|恒星形成|极地观测',
 '字体设计|无障碍阅读|交互手势|空间照明|独立杂志|工业设计|信息层级|建筑摄影|品牌识别|声音设计|数字排版|产品原型'
].map(s=>s.split('|'))
const channelOf=new Map()
namesByChannel.forEach((line,i)=>line.split('|').forEach(s=>{
 for(const name of [s,s+' · 对谈']){
  channelOf.set(name,channels[i])
  if(!shows.includes(name))shows.push(name)
 }
}))
const dateLabel=d=>{const time=new Date(Date.UTC(2026,11,16-d));return (time.getUTCMonth()+1)+'月'+time.getUTCDate()+'日'}
const leadsPod=['重新理解','关于','从','再看','走近','读懂']
const endsPod=['背后的关键选择','，还有哪些常见误解？','谈起，下一步会发生什么？','的十年变化','的幕后团队','的成本与代价']
const speakers=['陈默','林清','周远','吴一帆','张宁','温岚','许青','方晓','李维','徐晨','叶舟']
const feedMap=new Map(shows.map(s=>[s,[]]))
for(const [i,x] of byKind('播客').entries()){
 x.age=[0,0,1,1,2,3,4][i];x.guest=speakers[i];feedMap.get(x.s).push(x)
}
shows.forEach((s,i)=>{
 const list=feedMap.get(s),c=channels.indexOf(channelOf.get(s))
 const total=i===1?128:5+(i*7)%19
 for(let j=list.length;j<total;j++){
  const subject=subjects[c][(i+j)%12],k=(Math.floor(j/12)+i+j)%6
  const guest=speakers[(i*3+j)%speakers.length],age=5+Math.floor(i/6)+j*2
  const x={id:data.length,kind:'播客',s,t:leadsPod[k]+subject+endsPod[k],guest,
   p:'对谈'+guest+'，从实际案例出发，讨论'+subject+'的变化。',date:dateLabel(age),age,extra:String(32+(i*7+j)%54),fixture:true}
  elapsed[x.id]=0;data.push(x);list.push(x)
 }
})
const confTopics=['人工智能','计算基础设施','创业与投资','科学研究','产品设计']
const families=[
 ['OCP Global Summit',1],['All-In Liquidity',2],['Agentic AI Summit',0],['AI Ascent',0],
 ['All-In Davos',2],['OCP APAC',1],['Frontier & Pioneer',3],['YC Startup School',2],
 ['Mistral AI Now',0],['Open Compute Forum',1],['Design Matters',4],['Future of Science',3],
 ['Neural Systems',0],['Scale Up',2],['Hardware Week',1],['Data & Society',3],
 ['Type Conference',4],['AI Research Days',0],['Design Systems',4],['Open Science',3],
 ['Cloud Native Forum',1],['Founders Day',2],['Interface Summit',4],['Vision Track',0]
]
const talks=[
 ['从推理到行动','智能体的长期记忆','评估真实任务的完成度','对齐与可信度','模型训练的新边界','多模态模型'],
 ['数据中心的供电设计','液冷系统的维护成本','下一代机柜的互联','开放计算的产业协作','芯片封装与内存带宽','推理负载与能耗'],
 ['创业团队的早期决策','定价和现金流','增长与留存','资本市场的风险偏好','跨境市场的进入策略','组织规模的边界'],
 ['从假说到实验','复杂系统的可预测性','科研工具的新范式','测量不确定性','科学数据的共享','基础研究的长期价值'],
 ['界面里的阅读节奏','从原型到产品','交互反馈的时间尺度','为无障碍设计','动态字体与信息层级','设计系统的演进']
]
const editions=new Map(),confYears=['2026','2025','2024','2023','2022','2021']
const originals=byKind('会议')
for(const y of confYears)families.forEach(([s,k],i)=>{
 const key=s+' · '+y,entries=[]
 const size=i===0&&y==='2026'?56:3+(i*17+Number(y))%12
 for(let j=0;j<size;j++){
  const guest=speakers[(i+j)%speakers.length]
  const x=j===0&&y==='2026'&&originals[i]||{id:data.length,kind:'会议',date:y,s,t:talks[k][j%6]+(j<6?'':'：'+['实地案例','工程挑战','未来展望','研究进展','经验与教训','实践路径','评估方法','现场问答','开放问题'][Math.floor(j/6)-1]),p:guest+' 分享了关于'+talks[k][j%6]+'的观察。',fixture:true}
  if(x.id===data.length)data.push(x)
  Object.assign(x,{edition:key,family:i,track:confTopics[k],guest,order:j+1,format:['主旨演讲','圆桌讨论','专题分享'][j%3]})
  entries.push(x)
 }
 editions.set(key,entries)
})
const fixedShows=new Set(shows.slice(0,4))
let mediaGroup='',editionYear='',family='',backState=null,mediaView='首页'
function resetMedia(){
 mediaGroup=editionYear=family='';backState=null;mediaView='首页'
}
function mediaMatch(x,q){
 if(tab==='会议'&&((source&&source!==x.edition)||(editionYear&&x.date!==editionYear)||(family&&x.s!==family)||(mediaGroup&&x.track!==mediaGroup)))return false
 if(tab==='播客'&&((source&&x.s!==source)||(mediaGroup&&channelOf.get(x.s)!==mediaGroup)))return false
 if(unread&&read.has(x.id))return false
 return match([x.kind,x.s,x.t,x.p,x.date,x.guest,x.extra,x.track,channelOf.get(x.s)].join(' '),q)
}
function mediaArt(i,size){
 const s=shows[i].split(' · ')[0]
 const variant=shows[i].includes(' · '),color=colors[(i+Math.floor(i/7))%6]
 const motif=i%5
 const paths=motif===0?Array.from({length:10},(_,j)=>'<circle cx="'+(44+j*7)+'" cy="129" r="'+(50-j*3)+'"/>').join(''):
 motif===1?Array.from({length:15},(_,j)=>'<path d="M'+(j*12-20)+' 160 l35 -77 33 78"/>').join(''):
 motif===2?Array.from({length:11},(_,j)=>'<ellipse cx="92" cy="134" rx="69" ry="31" transform="rotate('+j*11+' 92 134)"/>').join(''):
 motif===3?Array.from({length:12},(_,j)=>'<path d="M0 '+(149-j*4)+' h38 l27 -24 h47 l38 -24"/>').join(''):
 Array.from({length:12},(_,j)=>'<path d="M-8 '+(88+j*6)+' Q 58 '+(154-i%4*24-j*3)+' 80 '+(106+j*4)+' T170 '+(76+j*6)+'"/>').join('')
 return '<svg aria-hidden="true" class="art" width="'+size+'" viewBox="0 0 150 150"><rect width="150" height="150" fill="'+color+'"/><g stroke="'+(color===colors[4]?'#352e22':'#fff1cf')+'" fill="none">'+paths+'</g><g fill="'+(color===colors[4]?'#352e22':'#fff1cf')+'"><text font-weight="700" x="12" y="38" font-size="22">'+s+'</text><text x="13" y="63" font-size="13">'+(variant?'人物对谈':channelOf.get(s))+'</text></g></svg>'
}
const selection=(key,caption,opts,value)=>'<select aria-label="'+caption+'" data-choice="'+key+'">'+['',...opts].map(t=>'<option value="'+t+'" '+(value===t?'selected':'')+'>'+(t||caption)+'</option>').join('')+'</select>'
const medBtn=(key,text,on)=>btn('view:'+key,text,on?'active':'')
const medMore=(n,unit)=>n>limit?btn('more','再显示 '+Math.min(n-limit,24)+' '+unit+'　·　共 '+n+' '+unit,'more link'):''
function showTile(name){
 const i=shows.indexOf(name)
 return btn('show:'+i,art(i,'100%')+'<b>'+name+'</b><small>'+feedMap.get(name).length+' 期</small>','tile')
}
function mediaLine(x){
 if(tab==='播客'&&!source)return row(x)
 let lead,meta,stamp
 if(tab==='播客'){
  const progress=elapsed[x.id]
  lead=btn('listen:'+x.id,'▶','round listen',progress?'继续收听':'播放单集')
  meta=x.guest+'　·　'+x.extra+' 分钟'+(progress?'　·　<span class="blue">已听 '+time(progress)+'</span>':'')+'　·　'+x.p
  stamp=x.date
 }else{
  lead='<small class="trackNo">'+String(x.order).padStart(2,'0')+'</small>'
  meta=x.guest+'　·　'+x.format+(source?'':'　·　'+x.s)
  stamp=source?'':x.date
 }
 const title=btn('open:'+x.id,'<div class="copy"><b>'+x.t+'</b><p>'+meta+'</p></div><time>'+stamp+'</time>','mediaTitle')
 return '<div class="row mediaLine">'+lead+title+plus(x)+'</div>'
}
function mediaRows(items){
 if(!items.length&&source)return '<div class="empty">此处没有匹配的资料。　'+link('allInSource','显示全部内容')+'</div>'
 return items.slice(0,limit).map(mediaLine).join('')+medMore(items.length,tab==='播客'?'期':'篇')||empty()
}
function mediaHeader(left,right){
 return '<div class="mediaBar"><div class="line">'+left+'</div><div class="line">'+right+'</div></div>'
}
function podcastPage(items){
 const directory=mediaView==='节目'&&!source
 const resume=!directory&&!source&&!mediaGroup&&!unread&&!$('input').value&&mediaView==='首页'
 if(!resume&&playing)stop()
 const groupSelect=selection('mediaGroup','全部主题',channels,mediaGroup)
 const count=srcs(items).length
 if(directory){
  const names=srcs(items)
  if(mode==='名称')names.sort((a,b)=>a.localeCompare(b,'zh',{numeric:true}))
  return mediaHeader(link('view:首页','‹　返回单集')+'<small>'+count+' 档节目</small>',groupSelect+link('mode:'+(mode==='名称'?'更新':'名称'),mode==='名称'?'按名称 ↓':'最近更新 ↓'))+
   (count?'<div class="catalogGrid">'+names.slice(0,limit).map(showTile).join('')+'</div>'+medMore(count,'档'):empty())
 }
 const right='<div class="rail compactRail podcastRail">'+between('我的节目',link('view:节目','全部 '+shows.length+' 档　›'))+
 '<div class="between sub"><small>固定节目</small>'+link('manageShows','管理')+'</div><div class="series">'+[...fixedShows].map(showTile).join('')+'</div>'+
 '<div class="between sub"><small>按主题浏览</small><small>节目数</small></div>'+channels.map(g=>btn('channel:'+g,g+'<small>'+shows.filter(s=>channelOf.get(s)===g).length+'</small>',g===mediaGroup?'active':'')).join('')+'</div>'
 let main
 if(source){
  const i=shows.indexOf(source)
  main=mediaHeader(link('mediaBack','‹　返回'),link('fix:'+i,fixedShows.has(source)?'取消固定':'固定节目'))+
   '<div class="profile">'+art(i,82)+'<div><h2>'+source+'</h2><p>'+channelOf.get(source)+'　·　共 '+feedMap.get(source).length+' 期</p></div></div>'
 }else if(resume)main=between('接着听',plus(data[episode]))+player()
 else main=mediaHeader(link('resume','‹　接着听'),groupSelect+link('view:节目','节目目录'))
 const feed=items.filter(x=>!resume||x.id!==episode)
 const title=resume?'最近更新':source&&feed.length===feedMap.get(source).length?'全部单集':(mediaGroup&&!source?mediaGroup+'　':'')+feed.length+' 期单集'
 return '<div class="columns"><div>'+main+between(title,resume?link('view:单集','全部单集'):link('view:节目','浏览节目'))+mediaRows(feed)+'</div>'+right+'</div>'
}
const confPalette=['#315867','#814a3d','#315f52','#66638a','#814a3d','#315867','#4a474b','#a9582d','#40506a','#39625e','#774962','#665d3b']
function cover(first,count){
 const {s,date,family:i,edition}=first
 const n=editions.get(edition).length
 const longest=Math.max(...s.split(' ').map(w=>w.length))
 const scale=Math.min(15.6,114/longest)
 const caption=count===n?n+' 篇资料':count+' / '+n+' 篇匹配'
 return btn('edition:'+first.id,'<span class="cover" style="--size:'+scale+'cqw;background:'+confPalette[i%12]+'">'+s.split(' ').join('<br>')+'<i>'+date+'</i></span><small>'+caption+'　›</small>','edition',s+' '+date)
}
function conferencePage(items){
 if(source){
  const entries=editions.get(source),x=entries[0]
  const other=confYears.map(y=>editions.get(x.s+' · '+y)[0])
  const side='<div class="rail compactRail"><h3>同系列会议</h3>'+other.map(a=>btn('switchEdition:'+a.id,a.date+' 年<small>'+editions.get(a.edition).length+' 篇</small>',source===a.edition?'active':'')).join('')+'</div>'
  return '<div class="columns"><div>'+mediaHeader(link('mediaBack','‹　返回会议书架'),'<small>'+x.track+'</small>')+'<div class="profile"><div><h2>'+source+'</h2><p>'+(items.length===entries.length?'共 '+entries.length+' 篇资料':items.length+' / '+entries.length+' 篇匹配')+'</p></div></div>'+mediaRows(items)+'</div>'+side+'</div>'
 }
 const grouped=Map.groupBy(items,x=>x.edition)
 const menu=selection('editionYear','全部年份',confYears,editionYear)+selection('mediaGroup','全部主题',confTopics,mediaGroup)+selection('family','全部系列',families.map(f=>f[0]).sort(),family)
 const views='<div class="switch">'+medBtn('首页','封面',mediaView==='首页')+medBtn('目录','目录',mediaView==='目录')+medBtn('演讲','演讲',mediaView==='演讲')+'</div>'
 const top=mediaHeader(menu+'<small>'+grouped.size+' 场</small>',views)
 if(!items.length)return top+empty()
 if(mediaView==='演讲')return top+mediaRows(items)
 const page=[...grouped.values()].slice(0,limit)
 const years=Map.groupBy(page,rows=>rows[0].date)
 let html=''
 for(const [y,sets] of years){
  html+=between(y+' 年　<small>'+[...grouped.values()].filter(rows=>rows[0].date===y).length+' 场</small>')
  if(mediaView==='目录')html+=sets.map(rows=>{
   const x=rows[0]
   return btn('edition:'+x.id,'<i style="background:'+confPalette[x.family%12]+'"></i><b>'+x.s+'</b><small>'+x.track+'</small><small>'+rows.length+' 篇</small>'+icon('展开',15),'directoryLine')
  }).join('')
  else html+='<div class="cards">'+sets.map(rows=>cover(rows[0],rows.length)).join('')+'</div>'
 }
 return top+'<div class="yearGroups">'+html+'</div>'+medMore(grouped.size,'场')
}
function showManagement(){
 modal('固定节目　<small>最多 4 档</small>','<label class="lookup">'+icon('搜索')+'<input type="search" id="lookup" aria-label="搜索节目" placeholder="输入节目名称"></label><p id="pinHint" class="sub"></p><div id="results"></div>')
 $('#lookup').oninput=()=>showChoices()
 showChoices()
 $('#lookup').focus()
}
function showChoices(){
 const q=norm($('#lookup').value)
 const names=[...new Set([...fixedShows,...shows])].filter(s=>norm(s).includes(q))
 $('#pinHint').textContent='已固定 '+fixedShows.size+' / 4'
 $('#results').innerHTML=names.map(s=>'<div class="entry">'+btn('show:'+shows.indexOf(s),'<span>'+s+'</span><small>'+feedMap.get(s).length+' 期</small>')+link('fix:'+shows.indexOf(s),fixedShows.has(s)?'取消固定':'固定')+'</div>').join('')||'<p class="empty">未找到节目</p>'
}
function fixShow(i){
 const s=shows[i]
 if(fixedShows.has(s))fixedShows.delete(s)
 else if(fixedShows.size<4)fixedShows.add(s)
 else {
  if(!dlg.open)showManagement()
  $('#pinHint').textContent='已固定 4 档，请先取消一档。'
  return
 }
 if(dlg.open)showChoices()
 draw()
}
function drill(value){
 if(!source)backState={mediaView,mediaGroup,editionYear,family,mode,limit,unread,q:$('input').value,scroll:$('#scroll').scrollTop}
 source=value
 mediaGroup=editionYear=family=''
 // 仅清除已由选中节目或届次表达的条件，保留嘉宾和演讲关键词。
 const q=$('input').value.trim()
 if(match(value,q))$('input').value=''
}
function returnShelf(){
 const prev=backState
 clear()
 if(prev){
  ;({mediaView,mediaGroup,editionYear,family,mode,limit,unread}=prev)
  $('input').value=prev.q
 }
 draw()
 $('#scroll').scrollTop=prev?.scroll||0
}
document.addEventListener('change',e=>{
 const field=e.target.dataset.choice
 if(!field)return
 if(field==='editionYear')editionYear=e.target.value
 if(field==='family')family=e.target.value
 if(field==='mediaGroup')mediaGroup=e.target.value
 limit=24;draw();$('#scroll').scrollTop=0
})
