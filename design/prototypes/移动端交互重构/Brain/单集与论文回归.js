// 从场景入口点按真实控件。全程只使用合成书架。
(()=>{
 const saved=structuredClone(snapshot()),oldKey=sceneKey,errors=[];let count=0;
 const find=a=>app.querySelector('[data-act="'+a+'"]');
 const ok=(v,error)=>{if(!v)throw Error(error)};
 const hit=a=>{let el=find(a);ok(el&&!el.disabled,'缺少 '+a);el.click()};
 function test(k,f){count++;try{scene(k);f()}catch(e){errors.push(k+' '+e.message)}}
 test('shows',()=>{
  ok(catalogGroups(matchingDocs()).length===60&&matchingDocs().length===3291,'节目数');
  ok(Math.max(...catalogGroups(matchingDocs()).map(x=>x.ids.length))===529,'最大节目');
  hit('podFilter');hit('podScope:single');ok(matchingDocs().length===18&&new Set(matchingDocs().map(sourceOf)).size===14,'单集分组');
  hit('podFilter');hit('podScope:playlist');ok(matchingDocs().length===11,'播放列表');hit('podFilter');hit('podScope:all');
  hit('catalogView:groups');hit('catalogView:docs');ok(matchingDocs().length===3291,'跨节目单集重复')
 });
 test('shows',()=>{
  const largest=catalogGroups(matchingDocs()).find(g=>g.ids.length===529);
  hit('source:'+largest.ids[0]);current().term='529';ok(issuesList().includes('第 529 期'),'按期号查找');
  current().term='完全不存在的单集';ok(issuesList().includes('没有找到'),'无结果未提示');
 });
 test('singles',()=>{
  hit('read:22');hit('star');hit('note');state.draft='保留我的标记';hit('save');
  state.part[22]=1;state.progress[22]=53;const size=state.docs.length;
  hit('oneJoin:22');hit('dismiss');ok(allSingles().length===18,'取消即订阅');
  hit('oneJoin:22');act('oneConfirm:23');ok(!isFollowing(22),'错误节目订阅');hit('oneConfirm:22');act('oneConfirm:22');
  hit('oneShow:22');ok(sourceDocs(22).length===2&&state.docs.length===size&&allSingles().length===18,'错误归档');
  ok(state.notes.some(n=>n.id===22&&n.text==='保留我的标记')&&state.star.has(22)&&state.progress[22]===53&&state.part[22]===1,'阅读记录丢失');
  hit('back');ok(catalogGroups(matchingDocs()).length===60,'订阅后节目重复');hit('podFilter');hit('podScope:playlist');ok(matchingDocs().length===11&&matchingDocs().includes(22),'列表归属丢失');
  hit('read:22');ok(!find('oneJoin:22')&&find('oneShow:22'),'已订阅仍提示订阅');
 });
 test('shows',()=>{
  const n=state.docs.length;hit('add');hit('oneAdd');$('#oneURL').value='https://example.invalid/';hit('oneParse');ok($('.oneError')&&!find('oneAccept'),'外链误收录');
  hit('oneExample');hit('oneAccept');hit('oneList');ok(find('read:26')&&allSingles().length===19,'未收入单集');
  hit('add');hit('oneAdd');hit('oneExample');ok(!find('oneAccept'),'重复确认');hit('oneRead:26');ok(state.docs.length===n+1&&readerID()===26,'重复收录')
 });
 test('oneJoined',()=>{
  hit('add');hit('oneAdd');hit('oneExample');hit('oneAccept');hit('oneRead:26');hit('back');ok(current().kind==='source'&&sourceDocs(22).length===3&&allSingles().includes(26),'已订阅的新单集归错')
 });
 test('shows',()=>{
  $('#term').value='工程现场';$('#term').dispatchEvent(new Event('input',{bubbles:true}));ok(!!find('source:22')&&catalogGroups(matchingDocs()).length===1,'来源搜索分组');
  hit('podFilter');hit('podScope:single');ok(matchingDocs().length===2,'单集搜索范围');
 });
 test('papers',()=>{
  ok(matchingDocs().length===73,'论文数');hit('pdfFilter:pdf');ok(matchingDocs().length===28&&matchingDocs().every(hasPaperPDF),'本地 PDF 总数');
  hit('pdfFilter:text');ok(matchingDocs().length===45&&!find('pdfOpen:20'),'纯文字有 PDF');act('pdfOpen:20');ok(!current(),'打开不存在附件');
  hit('pdfFilter:all');ok(find('pdfOpen:18')&&find('pdfOpen:2')&&!find('pdfOpen:20'),'行入口');
 });
 test('hasPDF',()=>{
  hit('pdfOpen:2');ok(current().page===1,'首次定位');act('pdfPage:0');ok(current().page===1,'负页码');hit('pdfPage:2');
  hit('pdfText');ok(readerID()===2&&isRead(),'没有同篇文字稿');hit('pdfOpen:2');ok(current().page===2&&state.stack.length===1,'阅读器循环');
  hit('back');ok(state.papers.filter==='pdf'&&state.papers.pages[2]===2,'筛选丢失');hit('pdfOpen:2');ok(current().page===2,'再次打开');
  hit('back');hit('pdfOpen:18');ok(current().page===1,'不同论文页码串用');
 });
 test('sourceB',()=>{
  const n=state.stack.length;$('#flow').scrollTop=41;const old=$('#flow').scrollTop;
  hit('pdfOpen:18');hit('pdfPage:2');hit('pdfPage:3');ok($('.pdfSheet figure'),'图表缺失');hit('pdfText');
  ok(pageB()==='sourceB'&&current().docID===18&&state.stack.length===n&&$('#bAnchor mark')&&Math.abs($('#flow').scrollTop-old)<2,'原段定位或导航丢失')
 });
 test('pdfOriginal',()=>{
  if(!wide()||!showSide())hit('panelOpen:目录');hit('pdfPage:4');ok(current().page===4&&!state.open,'目录未跳转');act('pdfPage:5');ok(current().page===4,'溢出页码');
 });
 test('papers',()=>{
  const n=state.docs.length;hit('pdfImport');hit('pdfImportAccept');ok(readerID()===27&&current().kind==='pdf'&&state.docs.length===n+1,'导入失败');
  hit('back');hit('pdfImport');ok(!find('pdfImportAccept'),'重复导入');$('.sheet [data-act="pdfOpen:27"]').click();ok(state.docs.length===n+1,'一文多份')
 });
 test('revoked',()=>{act('pdfOpen:18');ok(current()?.kind!=='pdf','撤权仍可阅读')});
 test('empty',()=>{act('cat:播客');hit('add');hit('oneAdd');hit('oneExample');hit('oneAccept');hit('oneList');ok(matchingDocs().length===1,'首次收录')});
 test('paperScale',()=>{ok(matchingDocs().length>1000,'大规模论文');const snap=structuredClone(snapshot());scene('empty');applySnapshot(snap);ok(matchingDocs().length>1000,'规模切换丢失')});
 test('podcastScale',()=>{ok(catalogGroups(matchingDocs()).length>=100,'大规模节目')});
 sceneKey=oldKey;applySnapshot(saved);return JSON.stringify({count,errors})
})()
