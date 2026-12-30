// 在 index.html 的单机组件测试环境运行。只操作合成场景。
(()=>{
 const pages=['today','shelf','review','mine','change','sourceB','decision'];
 const errors=[], rows=[];
 const restored={device,dark,only,compare,aside,guides,previewSize,sceneKey,state};
 const articles=articleData.slice(baseArticles);
 const scroll=['#flow','#sideList','#categories','.sheet','#results'].map(selector=>{
  const el=app.querySelector(selector);
  return {selector, top:el?.scrollTop, left:el?.scrollLeft}
 });
 const readerTouched=touchedReader!==null, wasRelaying=relaying;
 const epsilon=1e-6; // 仅消除相减产生的浮点误差。
 const equal=(a,b)=>Math.abs(a-b)<=epsilon;
 const check=(ok,where,rule,actual)=>{if(!ok)errors.push({...where,rule,actual})};
 const find=selector=>{
  const el=app.querySelector(selector);
  if(!el)throw Error('缺少 '+selector);
  return el
 };
 const box=el=>el.getBoundingClientRect();
 const rect=(el,screen)=>{
  const {left,top,width,height}=box(el);
  return [left-screen.left,top-screen.top,width,height]
 };
 const sameRect=(a,b)=>a.every((value,i)=>equal(value,b[i]));
 const rendered=el=>{
  const css=getComputedStyle(el);
  return el.getClientRects().length>0&&css.visibility==='visible'
 };
 const targetSelector='button, a[href], input:not([type="hidden"]), select, textarea, [role="button"], [data-act]';
 let navReference;

 function checkFrame(where, open, dividerReference){
  const screen=box(app);
  const row={...where};
  rows.push(row);
  check(screen.width===1100&&screen.height===820,where,'画布尺寸',[screen.width,screen.height]);
  check(app.classList.contains('pad')&&app.classList.contains('only')&&
   app.classList.contains('dark')===(where.theme==='dark'),where,'设备或主题',app.className);
  check(!state.sheet&&(pages.indexOf(where.page)<4
   ? !current()&&state.tab===where.page : pageB()===where.page),where,'场景',{tab:state.tab,page:pageB(),sheet:state.sheet});

  const bar=find('.bar'), brand=find('.bar .brand svg'), nav=find('.bar .nav');
  const rightmost=Math.max(...Array.from(bar.querySelectorAll('svg')).filter(rendered).map(el=>box(el).right));
  const left=box(brand).left-screen.left, right=screen.right-rightmost;
  row.icons={left,right,difference:Math.abs(left-right)};
  check(rendered(brand)&&box(brand).width>0&&box(brand).height>0&&
   Number.isFinite(right)&&left>=36&&right>=36&&row.icons.difference<=2,where,'顶栏图形边距',row.icons);

  row.nav=rect(nav,screen);
  check(equal(row.nav[0]+row.nav[2]/2,screen.width/2),where,'导航居中',row.nav);
  if(!navReference)navReference=row.nav;
  check(sameRect(row.nav,navReference),where,'导航位移',{expected:navReference,actual:row.nav});
  for(const action of ['tab:today','tab:shelf','tab:review','tab:mine','find','add','aside']){
   const control=bar.querySelector('[data-act="'+action+'"]');
   check(control&&!control.matches(':disabled,[aria-disabled="true"]')&&rendered(control),where,'顶栏入口 '+action);
  }
  for(const el of app.querySelectorAll(targetSelector)){
   if(!rendered(el)||el.matches(':disabled,[aria-disabled="true"]'))continue;
   const {width,height}=box(el);
   check(width>=44&&height>=44,where,'点击区域',{
    action:el.dataset.act||el.getAttribute('aria-label')||el.id||el.localName,width,height
   });
  }

  const side=app.querySelector('aside');
  check(Boolean(side&&rendered(side))===open&&showSide()===open,where,'右栏开合状态');
  if(!open||!side){
   row.bodySkip=!open?'右栏收起':'缺少右栏';
   return dividerReference
  }
  const sideBox=box(side), sideCSS=getComputedStyle(side);
  const main=find('#main'), content=find('#main #flow .content');
  const bodyLeft=box(content).left+parseFloat(getComputedStyle(content).paddingLeft)-screen.left;
  const bodyRight=screen.right-(sideBox.right-parseFloat(sideCSS.paddingRight));
  row.body={left:bodyLeft,right:bodyRight,difference:Math.abs(bodyLeft-bodyRight)};
  if(where.page==='sourceB')row.bodySkip='阅读页允许窄行宽';
  else check(row.body.difference<=2,where,'主栏文字与右栏内容边距',row.body);

  const [x,y,,height]=rect(side,screen);
  const width=parseFloat(sideCSS.borderLeftWidth);
  row.divider={x,y,height,width,style:sideCSS.borderLeftStyle,color:sideCSS.borderLeftColor};
  check(equal(sideBox.left,box(main).right)&&width>0&&height>0&&
   !['none','hidden'].includes(row.divider.style),where,'分隔线须位于主栏边界',row.divider);
  if(!dividerReference)return row.divider;
  check(Object.keys(dividerReference).every(key=>row.divider[key]===dividerReference[key]),
   where,'分隔线与今天页一致',{expected:dividerReference,actual:row.divider});
  return dividerReference
 }

 try{
  only=true;device='pad';previewSize=dims.pad;relaying=true;
  for(const theme of ['light','dark']){
   dark=theme==='dark';
   let dividerReference;
   for(const page of pages){
    try{scene(page)}catch(e){errors.push({theme,page,rule:'载入场景',actual:e.message});continue}
    for(const phase of ['展开','收起','重新展开']){
     const where={theme,page,phase};
     if(phase!=='展开'){
      try{find('.bar [data-act="aside"]').click()}
      catch(e){errors.push({...where,rule:'切换右栏',actual:e.message})}
     }
     try{
      const reference=checkFrame(where,phase!=='收起',dividerReference);
      if(page==='today'&&phase==='展开')dividerReference=reference;
      else if(phase!=='收起')check(Boolean(dividerReference),where,'缺少今天页分隔线基准');
     }catch(e){errors.push({...where,rule:'读取布局',actual:e.message})}
    }
   }
  }
 }finally{
  try{
   ({device,dark,only,compare,aside,guides,previewSize,sceneKey,state}=restored);
   articleData.splice(baseArticles,articleData.length-baseArticles,...articles);
   render();
   for(const {selector,top,left} of scroll){
    const el=app.querySelector(selector);
    if(el&&top!==undefined){el.scrollTop=top;el.scrollLeft=left}
   }
   touchedReader=readerTouched?app.querySelector('#flow'):null;
  }finally{relaying=wasRelaying}
 }
 return JSON.stringify({ok:errors.length===0,count:rows.length,rows,errors})
})()
