// Run inside an offline, isolated instance of Brain/index.html with only synthetic fixtures.
(()=>{
 const props=('fontFamily fontSize lineHeight fontWeight letterSpacing textAlign color backgroundColor backgroundImage boxShadow borderRadius borderTop borderRight borderBottom borderLeft padding margin gap flexDirection justifyContent alignItems minWidth minHeight maxWidth maxHeight whiteSpace overflow overflowWrap textOverflow webkitLineClamp opacity transform').split(' ');
 const round=n=>Math.round(n*100)/100;
 function describe(el,screen) {
  const s=getComputedStyle(el),b=el.getBoundingClientRect();
  if(!b.width||!b.height||s.visibility==='hidden')return null;
  const role=el.localName+(el.id?'#'+el.id:'')+[...el.classList].map(x=>'.'+x).join('');
  const style=Object.fromEntries(props.map(k=>[k,s[k]]).filter(([,v])=>v!==''&&v!==undefined));
  const name=(el.getAttribute('aria-label')||el.getAttribute('title')||[...el.childNodes].filter(x=>x.nodeType===3).map(x=>x.nodeValue).join(' ').trim()||'').slice(0,52);
  const row={role,name,action:el.dataset.act||'',bounds:[round(b.x-screen.x),round(b.y-screen.y),round(b.width),round(b.height)],style};
  for(const a of ['aria-pressed','aria-selected','aria-current','aria-expanded','aria-disabled','disabled'])if(el.hasAttribute(a))row[a]=el.getAttribute(a);
  if(el.localName==='svg')row.icon=el.outerHTML;
  for(const pseudo of ['::after','::before']){
   const p=getComputedStyle(el,pseudo);
   if(p.content&&p.content!=='none'&&p.content!=='normal')row[pseudo]=Object.fromEntries(['content','width','height','position','left','top','bottom','right','backgroundColor','borderRadius','transform','color'].map(k=>[k,p[k]]))
  }
  return row;
 }
 window.handoff=(form,mode,from,to)=>{
  only=true;device=form;dark=mode==='dark';previewSize=dims[device];cutout='island';
  const data={form,mode,size:previewSize,metrics,frames:[],styles:[]},look=new Map();
  for(const [key,title,group,steps] of scenes.slice(from,to)){
   scene(key);
   const root=app.getBoundingClientRect(),css=getComputedStyle(app);
   if(!data.tokens)data.tokens=Object.fromEntries([...css].filter(k=>k.startsWith('--')).map(k=>[k.slice(2),css.getPropertyValue(k).trim()]));
   const rows=[],nodes=new Map();
   for(const e of app.querySelectorAll('*')){
    if(e.ownerSVGElement)continue;
    const r=describe(e,root);if(!r)continue;
    const style=JSON.stringify(r.style);
    if(!look.has(style)){look.set(style,data.styles.length);data.styles.push(r.style)}
    r.style=look.get(style);r.parent=nodes.get(e.parentElement)??-1;
    nodes.set(e,rows.length);
    rows.push(r)
   }
   data.frames.push({key,title,group,steps,rows,issues:audit().issues})
  }
  return JSON.stringify(data)
 }
})()
