// 12 月 15 日的示例选题。正文、原文和复盘都沿用书架的可读范围。
const briefStories=[
 {source:2,topic:'算力与能源',title:'机柜到货，电网却未必就绪',
  fact:'OCP 的演讲把供电时间列入机房的建设计划。即使设备已经到货，项目仍要等到电网能提供足够的电力才能投产。',
  insight:'单次推理更省电，总用电量仍可能上升。假设每次耗电减半，请求量增至三倍，总用电量就会增加一半。评估扩建需求时，还要看请求量。',
  context:[5,9]},
 {source:1,topic:'推理效率',title:'模型开始按问题难度分配算力',
  fact:'DeepMind 讨论了如何在有限的计算预算里，让模型直接回答简单问题，把更多时间留给需要分步验证的难题。',
  insight:'比较两个模型的推理成本时，可以把简单和困难的问题分开看。平均成本下降，可能只是简单问题占比更高。',
  context:[]},
 {source:3,topic:'模型训练',title:'小模型如何从老师的错误中学习',
  fact:'这篇蒸馏研究关注教师模型如何展示出错和修正的过程。学生模型可以看到推理在哪一步走偏，又怎样回到正确路径。',
  insight:'下次评估小模型，可以给它一道带有错误前提的题，观察它能否主动发现问题。这比只核对最后的答案更能检验纠错能力。',
  context:[6]}
]
const briefScene=new URLSearchParams(location.search).get('mac')
const quietDay=briefScene==='quiet'
let briefRead=briefScene==='briefRead'
const hasBrief=visible=>!quietDay&&visible.includes(0)&&briefStories.every(s=>visible.includes(s.source))

function briefPreview(visible){
 if(!hasBrief(visible))return '<p class="quietNote">'+(quietDay?'关注的主题今天暂无重要变化。':'当前可读资料不足，今天暂未生成简报。')+'</p>'
 if(briefRead)return `<button class="hero briefDone" onclick="openDoc(0)"><b>今日简报</b><span>已读</span><em>${data[0][2]}</em><span>重读 →</span></button>`
 const deck=visible.includes(9)?'上周你问过机房用电。若单次耗电减半，请求量增至三倍，总耗电仍会增加一半。':data[0][3]
 return `<section class="briefPreview" aria-label="今日简报">
  <button class="hero" onclick="openDoc(0)">
   <span class="edition">${icon('今天',18)}今日简报<i></i><small>${briefStories.length} 条要点　·　约 2 分钟</small></span>
   <span class="briefTitle"><strong>${data[0][2]}</strong><span class="briefArrow" aria-hidden="true">→</span></span>
   <span class="deck">${deck}</span>
  </button>
  ${briefStories.slice(1).map((story,i)=>`<button class="briefJump" onclick="jumpToStory(${i+1})"><span>${story.topic}</span><b>${story.title}</b>${icon('展开',14)}</button>`).join('')}
 </section>`
}
function jumpToStory(n){
 openDoc(0)
 const heading=document.getElementById('story-'+n)
 if(!heading)return
 heading.focus({preventScroll:true})
 heading.scrollIntoView({block:'start',behavior:'instant'})
 // 跳到最后一节本身不算读完。
 const scroller=heading.closest('#text')
 scroller.dataset.jump=scroller.scrollTop
}
function briefReference(i){
 const label=i===9?'上周的复盘':data[i][1]
 return `<button class="briefRef" onclick="openDoc(${i})" title="${esc(data[i][2])}" aria-label="${esc(label+' · '+data[i][2])}">${esc(label)}${icon('展开',13)}</button>`
}
function briefPaper(visible){
 if(!hasBrief(visible))return '<div class="scroll" id="text"><article class="paper"><p id="ref">这期简报暂不可用。</p></article></div>'
 return `<div class="scroll" id="text" onscroll="trackBrief(this)"><article class="paper briefPaper">
  <span class="kicker">今日简报　 /　 12 月 15 日</span>
  <h1>${data[0][2]}</h1>
  <small>${briefStories.length} 条要点　·　约 2 分钟　·　示例资料</small>
  ${visible.includes(9)?'<p id="ref">上周你问，推理成本下降，意味着耗电减少吗？今天从机房的供电计划说起，再看模型怎样分配算力、学习纠错。</p>':'<p id="ref">'+data[0][3]+'</p>'}
  ${briefStories.map(({source,topic,title,fact,insight,context},i)=>`
   <h2 tabindex="-1" id="story-${i}"><span>0${i+1}　${topic}</span>${title}</h2>
   <p><b>原文要点</b>${fact}</p>
   <p><b class="inference">${userName()} 判断</b>${insight}</p>
   <div class="briefSources">${[source,...context].filter(id=>visible.includes(id)).map(briefReference).join('')}</div>`).join('')}
  <div class="briefEnd"><button class="accent" onclick="finishBrief()">读完，返回今天 →</button></div>
 </article></div>`
}
function trackBrief(el){
 if(!el.isConnected||Math.abs(el.scrollTop-Number(el.dataset.jump))<1)return
 delete el.dataset.jump
 if(el.scrollTop>0&&el.scrollHeight-el.clientHeight-el.scrollTop<2)briefRead=true
}
function finishBrief(){
 briefRead=true
 if(page==='今天'&&!historyStack.length&&!focusMode&&variant==='A')back()
 else go('今天')
}
