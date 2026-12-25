'use strict';
(() => {
  const local=window.hakoTerminalLocal, get=id=>document.getElementById(id), workspace=get('terminal-workspace'), editor=get('terminal-editor'), trust=get('terminal-trust');
  const records=new Map(), encoder=new TextEncoder();
  let agent=null, scope=null, configuration=null, selected=null, editing=null, account=null, catalog=[], loaded=false;
  let backupBusy=false;
  const visible=()=>!get('terminal-page').hidden&&!get('dashboard').hidden;
  const canFocus=()=>visible()&&!editor.open&&!trust.open&&!get('app-dialog').open&&!get('terminal-connections').querySelector('details[open]');
  const terminalPath=id=>'/consilium/agents/terminal'+(id?'?agent='+encodeURIComponent(id):'');
  const live=record=>['connecting','ready','trust'].includes(record.state);
  function message(value){get('terminal-status').textContent=value;get('terminal-status').closest('.terminal-banner').hidden=!value||value==='已连接';}
  function report(error){message(error.message || String(error));}
  function labelButton(title, callback, className='quiet'){
    const button=document.createElement('button');button.type='button';button.className=className;button.textContent=title;
    button.addEventListener('click',()=>{try{callback();}catch(error){report(error);}});return button;
  }
  function reload(){const next=local.load(scope);const changed=JSON.stringify(next)!==JSON.stringify(configuration);configuration=next;if(changed)renderConnections();}
  function closeConnectionMenus(except){for(const menu of get('terminal-connections').querySelectorAll('details[open]'))if(menu!==except)menu.open=false;}
  function renderConnections(){
    const list=get('terminal-connections');list.replaceChildren();get('terminal-connection-count').textContent=configuration.connections.length;
    for(const connection of configuration.connections){
      const row=document.createElement('div');row.className='terminal-connection';
      const info=document.createElement('div');info.className='terminal-connection-info';
      const name=document.createElement('strong');name.textContent=connection.name;name.title=connection.name;
      const target=document.createElement('small');target.textContent=connection.shell?'本机 PowerShell':`${connection.username}@${connection.host}`;target.title=target.textContent;
      info.append(name,target);
      const menu=document.createElement('details');menu.className='terminal-connection-menu';
      const more=document.createElement('summary');more.textContent='⋯';more.setAttribute('aria-label','更多操作 '+connection.name);more.title='更多操作';
      const actions=document.createElement('div');actions.className='terminal-connection-actions';
      actions.append(labelButton('连接',()=>{menu.open=false;connectSaved(connection);}),labelButton('编辑',()=>{menu.open=false;edit(connection);}));
      menu.append(more,actions);menu.addEventListener('toggle',()=>{
        if(!menu.open)return;closeConnectionMenus(menu);menu.classList.remove('opens-up');
        if(actions.getBoundingClientRect().bottom>list.getBoundingClientRect().bottom)menu.classList.add('opens-up');
      });
      row.append(info,menu);list.append(row);
    }
    if(!configuration.connections.length){const empty=document.createElement('p');empty.className='terminal-local-note';empty.textContent='还没有保存的连接。';list.append(empty);}
  }
  document.addEventListener('click',event=>{if(!event.target.closest?.('.terminal-connection-menu'))closeConnectionMenus();});
  document.addEventListener('keydown',event=>{if(event.key==='Escape'){const menu=get('terminal-connections').querySelector('details[open]');if(menu){event.preventDefault();menu.open=false;menu.querySelector('summary').focus();}}});
  function renderTabs(){
    get('terminal-resume').hidden=records.size===0||visible();
    get('terminal-global-count').textContent=[...records.values()].filter(live).length+' 个活动会话';
    const tabs=get('terminal-tabs');tabs.replaceChildren();
    const current=[...records.values()].filter(r=>r.agentID===agent?.id);
    get('terminal-session-count').textContent=`${current.filter(live).length} / 8 个活动会话`;
    get('terminal-disconnect-all').disabled=!current.some(live);
    for(const record of current){
      const tab=document.createElement('div');tab.className='terminal-tab'+(record.id===selected?' is-current':'');
      const button=labelButton(`${record.probe?'测试 · ':''}${record.title} · ${stateTitle(record)}`,()=>select(record.id));
      button.id='terminal-tab-'+record.id;button.setAttribute('role','tab');button.setAttribute('aria-selected',String(record.id===selected));button.setAttribute('aria-controls',record.pane.id);
      const closeButton=labelButton('×',()=>close(record.id));closeButton.className='terminal-tab-close';closeButton.setAttribute('aria-label','关闭会话 '+record.title);
      tab.append(button,closeButton);tabs.append(tab);
    }
    for(const record of records.values())record.pane.hidden=record.id!==selected;
    get('terminal-empty').hidden=current.length>0;
    const record=records.get(selected);
    message(record?.message || (agent?'选择左侧操作，开始终端会话。':!loaded?'正在读取设备…':catalog.length?'所选设备不存在，请重新选择。':'还没有设备，请在总览中登记 Agent。'));
    get('terminal-reconnect').hidden=!record||live(record);
  }
  function stateTitle(record){return {connecting:'连接中',ready:'已连接',trust:'待确认主机',tested:'测试通过',failed:'失败',closed:'已断开'}[record.state];}
  function select(id){
    selected=id;renderTabs();const record=records.get(id);
    if(record&&canFocus())record.term.focus();
    requestAnimationFrame(()=>{if(record&&records.has(id)&&selected===id&&visible()&&!editor.open&&!trust.open){record.fit.fit();record.transport?.resize(record.term.cols,record.term.rows);if(canFocus())record.term.focus();}});
  }
  function renderEditorKind(){
    const power=get('terminal-kind').value==='powershell', key=get('terminal-auth').value==='privateKey';
    for(const name of ['host','port','username']){const input=get('terminal-'+name);input.required=!power;input.closest('label').hidden=power;}
    get('terminal-auth-row').hidden=power;
    get('terminal-password').closest('label').hidden=power||key;
    get('terminal-remember').closest('label').hidden=power||key;
    get('terminal-key-fields').hidden=power||!key;
    get('terminal-key-path').required=!power&&key;
    get('terminal-test').hidden=power;
    get('terminal-saved-fingerprint').parentElement.hidden=power;
  }
  get('terminal-kind').addEventListener('change',renderEditorKind);
  get('terminal-auth').addEventListener('change',renderEditorKind);
  function edit(connection){
    if(!scope)return;
    editing={...(connection || {id:crypto.randomUUID(),name:'',host:'',port:22,username:'',authentication:'password',password:'',fingerprint:'',remember:false})};
    get('terminal-editor-heading').textContent=connection?'编辑连接':'新增连接';
    for(const [id,key] of [['name','name'],['host','host'],['port','port'],['username','username'],['password','password']])get('terminal-'+id).value=editing[key] ?? (key==='port'?22:'');
    get('terminal-remember').checked=editing.remember;get('terminal-default').checked=configuration.defaultID===editing.id||!configuration.connections.length;
    get('terminal-delete').hidden=!connection;get('terminal-editor-error').hidden=true;
    get('terminal-kind').value=editing.shell || 'ssh'; get('terminal-auth').value=editing.authentication || 'password';
    get('terminal-key-path').value=editing.privateKeyPath || ''; get('terminal-key-passphrase').value=editing.privateKeyPassphrase || '';
    renderEditorKind();renderFingerprint();editor.showModal();
  }
  function renderFingerprint(){get('terminal-saved-fingerprint').textContent=editing.fingerprint?'已信任：'+editing.fingerprint:'尚未信任主机指纹';get('terminal-forget-fingerprint').hidden=!editing.fingerprint;}
  function formConnection(){
    if(get('terminal-kind').value==='powershell')return local.normalize({id:editing.id,name:get('terminal-name').value,shell:'powershell'});
    const value=local.normalize({...editing,shell:null,authentication:get('terminal-auth').value,privateKeyPath:get('terminal-key-path').value,privateKeyPassphrase:get('terminal-key-passphrase').value,name:get('terminal-name').value,host:get('terminal-host').value,port:get('terminal-port').value,username:get('terminal-username').value,
      password:get('terminal-password').value,remember:get('terminal-remember').checked});
    if(value.host!==editing.host||value.port!==editing.port)value.fingerprint='';
    return value;
  }
  function saveForm(intent){
    try{
      if(!get('terminal-form').reportValidity())return;
      const connection=formConnection();
      if(intent!=='save'&&!connection.shell&&connection.authentication==='password'&&!connection.password)throw new Error('请输入本次连接的 SSH 密码。');
      local.save(scope,connection,get('terminal-default').checked);reload();editor.close();
      if(intent!=='save')start(connection,intent==='test');
      else message('连接已保存在当前浏览器。');
    }catch(error){get('terminal-editor-error').textContent=error.message;get('terminal-editor-error').hidden=false;}
  }
  function connectSaved(connection){
    if(!connection.shell&&connection.authentication==='password'&&!connection.password){edit(connection);get('terminal-password').focus();return;}
    start(connection,false);
  }
  get('terminal-powershell').addEventListener('click',()=>{
    try {start({shell:'powershell',name:'本机 PowerShell'},false);} catch(error){report(error);}
  });
  function start(connection,probe){
    if(!agent?.online)throw new Error('设备当前离线，请刷新设备状态后重试。');
    if([...records.values()].filter(r=>r.agentID===agent.id&&live(r)).length>=8)throw new Error('当前设备最多同时打开 8 个终端会话。');
    const ordinal=1+[...records.values()].filter(r=>r.agentID===agent.id&&r.connection.id===connection.id).length;
    const record={id:crypto.randomUUID(),agentID:agent.id,scope:{...scope},connection:{...connection},probe,state:'connecting',title:connection.name+(ordinal>1?' · '+ordinal:''),message:'正在建立终端连接…'};
    const pane=document.createElement('div');pane.id='terminal-pane-'+record.id;pane.className='terminal-pane';pane.setAttribute('role','tabpanel');pane.setAttribute('aria-labelledby','terminal-tab-'+record.id);
    record.pane=pane;get('terminal-stage').append(pane);
    record.term=new Terminal({cursorBlink:true,convertEol:false,fontFamily:'Cascadia Code, Consolas, monospace',fontSize:14,scrollback:5000,
      theme:{background:'#111820',foreground:'#dce7eb',cursor:'#dce7eb'},allowProposedApi:false});
    record.fit=new FitAddon.FitAddon();record.term.loadAddon(record.fit);record.term.open(pane);
    record.term.onData(data=>send(record,encoder.encode(data)));
    record.term.onBinary(data=>send(record,Uint8Array.from(data,x=>x.charCodeAt(0))));
    record.term.onResize(({cols,rows})=>record.transport?.resize(cols,rows));
    record.term.attachCustomKeyEventHandler(event=>{
      if(event.type==='keydown'&&(event.ctrlKey||event.metaKey)&&event.shiftKey&&event.code==='KeyC'){
        if(record.term.hasSelection()){navigator.clipboard.writeText(record.term.getSelection()).catch(error=>{record.message='复制失败：'+error.message;if(selected===record.id)renderTabs();});}return false;
      }
      return true;
    });
    records.set(record.id,record);select(record.id);connect(record);
  }
  function send(record,bytes){try{record.transport?.send(bytes);}catch(error){record.message=error.message;if(record.id===selected)renderTabs();}}
  function connect(record){
    record.transport?.close();record.pendingOutput=0;record.state='connecting';record.message=record.connection.shell?'正在启动本机 PowerShell…':'正在连接 SSH…';record.offered=null;record.term.options.disableStdin=true;renderTabs();
    let transport;
    try {
      transport=new local.Session({agentID:record.agentID,csrf,connection:record.connection,columns:Math.max(2,record.term.cols),rows:Math.max(2,record.term.rows),probe:record.probe,
        onOutput:bytes=>{
          if(record.transport!==transport)return;
          record.pendingOutput=(record.pendingOutput||0)+bytes.byteLength;
          if(record.pendingOutput>1024*1024){transport.fail('终端输出过快，当前会话已关闭以避免页面阻塞。');return;}
          record.term.write(bytes,()=>{if(record.transport===transport)record.pendingOutput-=bytes.byteLength;});
        },
        onState:(state,message,offered)=>{
          if(record.transport!==transport)return;
          record.state=state;record.message=message;record.offered=offered;record.term.options.disableStdin=state!=='ready';
          if(state==='ready'){record.transport.resize(record.term.cols,record.term.rows);if(selected===record.id&&canFocus())record.term.focus();}
          if(state==='tested')record.term.writeln('\r\n连接测试成功。');
          renderTabs();if(state==='trust')showTrust();
        }});
      record.transport=transport;
    }catch(error){record.state='failed';record.message=error.message;renderTabs();}
  }
  function close(id){
    const record=records.get(id);if(!record)return;
    record.transport?.close();record.term.dispose();record.pane.remove();records.delete(id);
    record.connection.password='';
    if(selected===id)selected=[...records.values()].filter(r=>r.agentID===agent?.id).at(-1)?.id || null;
    renderTabs();
  }
  function showTrust(){
    if(trust.open||!visible())return;
    const record=[...records.values()].find(r=>r.agentID===agent?.id&&r.state==='trust');if(!record)return;
    trust.dataset.session=record.id;get('terminal-trust-target').textContent=`${record.connection.username}@${record.connection.host}:${record.connection.port}`;
    get('terminal-trust-fingerprint').textContent=record.offered;get('terminal-trust-error').hidden=true;trust.showModal();
  }
  function cancelTrust(){const record=records.get(trust.dataset.session);delete trust.dataset.session;if(record?.state==='trust'){record.transport.close();record.state='closed';record.message='尚未信任主机，连接已取消。';renderTabs();}trust.close();queueMicrotask(showTrust);}
  get('terminal-trust-confirm').addEventListener('click',()=>{
    const record=records.get(trust.dataset.session);if(!record||record.state!=='trust')return;
    try{
      const saved=local.load(record.scope).connections.find(x=>x.id===record.connection.id), original=record.connection;
      if(!saved||saved.host!==original.host||saved.port!==original.port||saved.username!==original.username
        ||(saved.fingerprint&&saved.fingerprint!==record.offered))throw new Error('连接配置已改变，请取消并使用最新配置重新连接。');
      local.save(record.scope,{...saved,fingerprint:record.offered});record.connection.fingerprint=record.offered;
      delete trust.dataset.session;trust.close();if(record.agentID===agent?.id)reload();connect(record);queueMicrotask(showTrust);
    }catch(error){get('terminal-trust-error').textContent=error.message;get('terminal-trust-error').hidden=false;}
  });
  get('terminal-trust-cancel').addEventListener('click',cancelTrust);trust.addEventListener('cancel',event=>{event.preventDefault();cancelTrust();});
  get('terminal-add').addEventListener('click',()=>edit(null));
  get('terminal-form').addEventListener('submit',event=>{event.preventDefault();saveForm(event.submitter?.value || 'save');});
  get('terminal-test').addEventListener('click',()=>saveForm('test'));
  get('terminal-editor-close').addEventListener('click',()=>editor.close());
  editor.addEventListener('close',()=>{get('terminal-password').value='';get('terminal-key-passphrase').value='';editing=null;});
  get('terminal-delete').addEventListener('click',async()=>{const id=editing?.id,owner=scope;if(!id||!await window.hakoDialogs.confirm('删除此连接？已经打开的会话会保留。',{title:'删除 SSH 连接',confirmLabel:'删除',danger:true}))return;if(scope?.account!==owner.account||scope?.agentID!==owner.agentID||editing?.id!==id)return;try{local.remove(owner,id);reload();editor.close();}catch(error){get('terminal-editor-error').textContent=error.message;get('terminal-editor-error').hidden=false;}});
  get('terminal-forget-fingerprint').addEventListener('click',async()=>{const target=editing;if(await window.hakoDialogs.confirm('清除已信任指纹？下次连接需要重新确认主机身份。',{title:'清除主机信任',confirmLabel:'清除信任',danger:true})&&editing===target){editing.fingerprint='';renderFingerprint();}});
  get('terminal-resume').addEventListener('click',()=>window.hakoNavigation.navigate(terminalPath(agent?.id)));
  get('terminal-agent').addEventListener('change',()=>window.hakoNavigation.navigate(terminalPath(get('terminal-agent').value)));
  get('terminal-disconnect-all').addEventListener('click',async()=>{const id=agent?.id;if(id&&await window.hakoDialogs.confirm('断开当前设备的全部终端会话？',{title:'断开终端会话',confirmLabel:'断开全部',danger:true}))for(const record of [...records.values()])if(record.agentID===id)close(record.id);});
  get('terminal-reconnect').addEventListener('click',()=>{const record=records.get(selected);if(!record||live(record))return;record.term.reset();connect(record);});
  const observer=new ResizeObserver(()=>{const record=records.get(selected);if(visible()&&record){record.fit.fit();}});observer.observe(get('terminal-stage'));
  window.addEventListener('storage',event=>{if(scope&&event.key===local.storageKey(scope))try{reload();}catch(error){report(error);}});
  function reset(){for(const record of records.values()){record.transport?.close();record.term.dispose();record.pane.remove();record.connection.password='';}records.clear();selected=null;agent=null;scope=null;configuration=null;editing=null;account=null;catalog=[];loaded=false;get('terminal-password').value='';get('terminal-resume').hidden=true;get('terminal-add').disabled=true;get('terminal-agent').disabled=true;for(const id of ['terminal-connections','terminal-tabs','terminal-agent'])get(id).replaceChildren();for(const dialog of [trust,editor])if(dialog.open)dialog.close();}
  function ensureAccount(){const value=get('account').textContent;if(account!==value){reset();account=value;}}
  async function backupConnections(operation){
    if(!scope||backupBusy)return;
    backupBusy=true;
    const owner={...scope}, buttons=[get('terminal-backup-save'),get('terminal-backup-pull')];
    buttons.forEach(button=>{button.disabled=true;});
    try{
      await window.hakoConnectionBackup.run({operation,kind:'terminal',scope:owner.agentID,
        current:()=>visible()&&scope?.account===owner.account&&scope?.agentID===owner.agentID,
        snapshot:()=>local.exportBackup(owner),
        restore:value=>{const count=local.importBackup(owner,value);reload();return count;},
        status:message=>{get('terminal-backup-status').textContent=message;}});
    }finally{backupBusy=false;buttons.forEach(button=>{button.disabled=!scope;});}
  }
  get('terminal-backup-save').addEventListener('click',()=>backupConnections('save'));
  get('terminal-backup-pull').addEventListener('click',()=>backupConnections('pull'));
  function chooseDevice(){
    const requested=window.location.pathname==='/consilium/agents/terminal'?new URLSearchParams(window.location.search).get('agent'):null;
    const value=requested?catalog.find(x=>x.id===requested):catalog.find(x=>x.id===agent?.id)||catalog.find(x=>x.online)||catalog[0];
    const changed=agent?.id!==value?.id;
    if(changed){configuration=null;get('terminal-backup-status').textContent='';get('terminal-connections').replaceChildren();get('terminal-connection-count').textContent='0';for(const dialog of [trust,editor])if(dialog.open)dialog.close();}
    agent=value?{...value}:null;scope=agent?{account,agentID:agent.id}:null;
    get('terminal-device').textContent=agent?agent.name+' · '+agent.id:'';
    const picker=get('terminal-agent');picker.replaceChildren();picker.disabled=!catalog.length;
    if(!agent){const option=document.createElement('option');option.value='';option.textContent=!loaded?'正在读取设备…':catalog.length?'请选择设备':'没有设备';picker.append(option);}
    for(const value of catalog){const option=document.createElement('option');option.value=value.id;option.textContent=value.name+' · '+(value.online?'在线':'离线');picker.append(option);}
    picker.value=agent?.id||'';get('terminal-add').disabled=!agent;
    get('terminal-powershell').hidden=agent?.modules?.localPowerShell?.version!==1;
    get('terminal-powershell').disabled=!agent?.online;
    for(const id of ['terminal-backup-save','terminal-backup-pull'])get(id).disabled=!agent||backupBusy;
    if(records.get(selected)?.agentID!==agent?.id)selected=[...records.values()].filter(r=>r.agentID===agent?.id).at(-1)?.id||null;
    if(!scope){get('terminal-connections').replaceChildren();get('terminal-connection-count').textContent='0';}
    renderTabs();
    if(scope){try{reload();}catch(error){get('terminal-add').disabled=true;report(error);}}
  }
  window.addEventListener('pagehide',reset);
  window.hakoTerminal={
    open(value){
      ensureAccount();
      window.hakoNavigation.navigate(terminalPath(value.id));
    },
    reset,
    setVisible(yes){
      if(yes){ensureAccount();chooseDevice();showTrust();if(selected)select(selected);}
      else {closeConnectionMenus();for(const dialog of [trust,editor])if(dialog.open)dialog.close();renderTabs();}
    },
    updateAgents(agents){
      ensureAccount();catalog=agents.map(value=>({...value}));loaded=true;
      for(const record of records.values())if(live(record)&&!catalog.some(x=>x.id===record.agentID&&x.online)){record.transport?.close();record.state='closed';record.message='设备已离线。';}
      chooseDevice();
    }
  };
})();
