// Mac 演示中的团队服务。状态仅存在当前页面，无配对、邀请或上传请求。
function teamDesign(ui){
 const {work,section,entry,link,flow,sheet,intro,warn,record,scenario,connected,online,refresh}=ui
 const people=['林溪','小禾']
 const privacy=new Map()
 let removed='',guestActive=true
 const accessible=i=>!ownerOf(i)||teamMode&&people.includes(ownerOf(i))
 const solo=scenario==='solo'
 let teamMode=!solo,invite='',target=2,visibility='仅自己',who=people[0],inference=false
 let executor='server',job=null
 const labels={mine:'我的资料',shared:'与我共享',public:'公共资料',all:'全部'}
 const ownerOf=i=>solo?'':i===4?'林溪':i===9?'小禾':''
 const group=i=>[1,6].includes(i)?'public':ownerOf(i)&&teamMode?'shared':'mine'
 const canUse=i=>group(i)!=='shared'||i===4
 const scope=i=>privacy.get(i)?.label||'仅自己'
 const caption=i=>group(i)==='shared'?ownerOf(i)+' 分享 · '+(canUse(i)?'可在本机复盘':'仅阅读'):group(i)==='public'?'公共资料 · 笔记私有':scope(i)
 const clock=()=>job?.state||'未提交'
 const radios=(name,items,value)=>'<div class="teamChoices">'+items.map(([v,t,d])=>
  '<label><input type="radio" name="'+name+'" value="'+v+'" '+(v===value?'checked':'')+' onchange="teamChange(this.name,this.value)"><span><b>'+t+'</b><small>'+d+'</small></span></label>').join('')+'</div>'
 const summary=()=>'<div class="teamDevice"><div class="miniMac" aria-hidden="true">'+icon('spark',21)+'</div><div><small>Spark Team</small><h2>工作室 Mac mini</h2><span class="'+(online()?'indicator':'warning')+'">'+(online()?'在线　·　局域网':'暂时离线')+'</span></div></div>'
 function overview(){
  return work('Spark Team',summary()+section('资料与服务')+
   entry('书架','团队书架','浏览我在这台设备上可访问的资料','server')+
   entry('任务','后台任务','录音转写、订阅更新和定时复盘','dispatch',job?clock():'选择设备')+
   entry('报告','存储与备份','已用 186 GB，共 1 TB · 昨晚已备份','teamBackup')+
   section('访问方式')+
   (teamMode?entry('我的','团队成员','当前身份为所有者。私人内容按成员隔离。','members',(people.length+1)+' 人'):entry('收录','邀请成员','邀请前，只有你能访问这台服务器。','invite'))+
   entry('切换','已配对设备','MacBook、iPhone · 仅限本人的设备','pairedList'),
   section('这台 Mac 可以休眠')+intro('任务交给 Mac mini 并收到确认后，合上 MacBook 也能继续处理。')+
   section('可用空间')+'<div class="teamMeter"><i></i></div>'+intro('剩余 814 GB')+
   link('查看我的任务','jobs','任务')+link('连接与同步','sync','切换'),teamMode?'所有者':'个人使用')
 }
 function members(){
  return work('团队成员',intro('每位成员都有自己的私人资料。这里只显示成员身份和共享权限。')+
   '<div class="person"><span>青</span><div><b>青禾　·　我</b><small>管理设备、备份与成员</small></div><em>所有者</em></div>'+
   people.map((p,i)=>'<div class="person"><span>'+p[0]+'</span><div><b>'+p+'</b><small>独立私人空间，访问团队共享资料</small></div><em>团队成员</em>'+flow('管理','member'+i,'inline')+'</div>').join('')+
   (guestActive?entry('我的','访客 · 阿澄','1 项授权　·　明天 18:00 到期','guest','仅阅读'):intro('没有有效的访客授权。'))+
   (invite?record('待接受　·　'+invite+'　'+flow('撤回邀请','cancelInvite','inline')):'')+
   '<div class="actions">'+flow('邀请成员','invite','primary')+'</div>',
   section('访客能看到什么')+intro('仅限明确指定给访客的资料。访客不自动加入团队共享范围。')+
   section('所有者权限')+intro('管理页面不提供私人内容浏览。主机管理员仍可能访问底层文件。')+link('返回 Spark Team','team','侧栏'),'工作室 Mac mini')
 }
 function share(){
  sheet('谁可以阅读？',intro(data[target][2])+
   radios('visibility',[['仅自己','仅自己','只有我能访问。'],['团队共享','团队共享','当前与以后加入的团队成员，不含访客。'],['指定成员','指定成员','仅所选成员可访问。']],visibility)+
   (visibility==='指定成员'?'<label class="scope">选择成员<select class="field" onchange="teamChange(\'who\',this.value)">'+people.map(p=>'<option '+(p===who?'selected':'')+'>'+p+'</option>').join('')+'</select></label>':'')+
   (visibility==='仅自己'?intro('收回其他成员对此资料的访问权限。'):'<label class="check"><input type="checkbox" '+(inference?'checked':'')+' onchange="teamChange(\'inference\',this.checked)">允许对方在本机模型中复盘</label>')+
   '<small>只分享正文。私人笔记、批注和对话留给自己。</small>','核对范围','shareCheck')
 }
 const machines={local:'这台 Mac',server:'工作室 Mac mini',cloud:'Spark Cloud'}
 function dispatch(){
  sheet('在哪里转写？',intro('会议录音　·　48 分钟　·　62 MB　·　本机文件')+
   radios('executor',[['local','这台 Mac','不传输录音。休眠时任务暂停。'],['server','工作室 Mac mini','传输录音，在 Spark Team 上执行。'],['cloud','Spark Cloud','上传至云端私人空间，可能产生费用。']],executor)+
   record('转写结果保存到　'+machines[executor]+'<br>可见范围　仅自己')+
   '<small>示例任务，不会传输真实录音。</small>',executor==='local'?'在本机开始':'核对传输内容','jobCheck')
 }
 window.teamChange=(k,v)=>{
  if(k==='executor'){executor=v;dispatch();return}
  if(k==='visibility'){visibility=v;share()}
  if(k==='who')who=v
  if(k==='inference')inference=v
 }
 function handle(id){
  switch(id){
   case 'teamBackup':sheet('Spark Team 备份',intro('昨晚 23:00 已备份。恢复前需在服务器上验证身份。')+record('范围　私人空间与团队共享资料<br>位置　工作室外接磁盘<br>上次校验　通过'));break
   case 'pairedList':sheet('已配对设备',record('MacBook　·　当前设备<br>iPhone　·　今天 09:18')+link('添加设备','pair','收录'));break
   case 'member0':case 'member1':
    removed=people[Number(id.slice(-1))]
    sheet('移除团队成员？',intro(removed+' 将失去此服务器的登录权限和团队共享访问权。')+record('撤销成员的设备授权和共享关系。<br>保留私人空间，等待本人重新授权或导出。')+warn('不能通过此操作查看或删除成员的私人资料。'),'移除成员','removeMember','danger border');break
   case 'removeMember':
    if(!removed||!people.includes(removed))break
    people.splice(people.indexOf(removed),1)
    for(const [i,item] of privacy)if(item.visibility==='指定成员'&&item.who===removed)privacy.delete(i)
    if(!people.length){teamMode=false;privacy.clear();guestActive=false}
    ui.prune();mac(teamMode?'members':'team');break
   case 'guest':
    sheet('访客访问期限',intro('阿澄　·　仅可阅读指定正文')+record('团队共享 · 周末阅读清单<br>明天 18:00 自动停止访问')+intro('不含其他团队资料、私人笔记和模型处理权限。提前结束后，已保存的副本无法收回。'),'提前结束访问','endGuest','danger border');break
   case 'endGuest':guestActive=false;mac('members');break
   case 'invite':sheet('邀请成员',intro('选择邀请身份。接受后才会取得权限。')+entry('我的','团队成员','独立私人空间，可看团队共享内容。','inviteFamily')+entry('书架','访客','仅阅读单独授权的资料。','inviteGuest'));break
   case 'inviteFamily':case 'inviteGuest':{
    const guest=id==='inviteGuest'
    sheet('核对邀请',record('工作室 Mac mini　·　'+(guest?'访客':'团队成员'))+intro(guest?'初始无可见资料，需逐项授权。':'可查看团队共享的正文，不可查看他人的私人笔记。')+'<small>只生成演示邀请，不联系任何人。</small>','创建示例邀请',guest?'guestPending':'teamPending');break}
   case 'guestPending':case 'teamPending':case 'cancelInvite':
    invite=id==='cancelInvite'?'':id==='guestPending'?'访客':'团队成员'
    if(teamMode)mac('members')
    else if(invite)sheet('等待接受',record(invite+'　·　待接受')+intro('个人空间仍然仅自己可见。'),'撤回邀请','cancelInvite')
    else mac('team')
    break
   case 'access':
    target=idx
    if(!teamMode||!online()||group(target)!=='mine'||!ui.inTeam(target))return sheet('暂时无法共享',intro('只有在线时才能更改自己在 Spark Team 上的资料权限。'))
    ;({visibility='仅自己',who=people[0],inference=false}=privacy.get(target)||{})
    share();break
   case 'shareCheck':
    sheet('确认访问范围',intro(data[target][2])+record('可见范围　'+(visibility==='指定成员'?who:visibility)+'<br>对方权限　'+(visibility==='仅自己'?'无':inference?'阅读与本机复盘':'仅阅读'))+intro('不允许编辑原文、转发或交给外部模型。撤回后无法收回他人已保存的副本。'),visibility==='仅自己'?'设为私有':'确认共享','applyAccess');break
   case 'applyAccess':
    privacy.set(target,{visibility,who,inference,label:visibility==='指定成员'?'已分享给'+who:visibility});refresh();break
   case 'dispatch':dispatch();break
   case 'jobCheck':
    if(!ui.canRun(executor))return sheet('执行位置不可用',intro('没有上传录音。可以改在本机处理。'),'重新选择','dispatch')
    if(executor==='local')return handle('queueJob')
    sheet('确认传输',record('录音文件　62 MB<br>从这台 Mac → '+machines[executor])+intro('仅发送所选录音。转写结果保存在执行设备，默认私有。'+(executor==='cloud'?'费用未知，可能按时长计费。':'')),'模拟提交','queueJob');break
   case 'queueJob':job={machine:machines[executor],state:'已排队'};mac('jobState');break
   case 'jobState':if(!job)return dispatch()
    sheet('会议录音转写',record('执行位置　'+job.machine+'<br>任务状态　'+job.state)+intro('示例队列，不运行真实任务。'),job.state==='已排队'?'取消任务':'返回任务中心',job.state==='已排队'?'cancelJob':'jobs');break
   case 'cancelJob':job.state='已取消';mac('jobState');break
   default:return false
  }
  return true
 }
 return {labels,group,accessible,canUse,caption,handle,overview,members,get teamMode(){return teamMode},task:()=>job?entry('任务','会议录音转写',job.machine,'jobState',job.state):''}
}
