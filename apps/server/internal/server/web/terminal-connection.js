'use strict';
(() => {
  const encoder = new TextEncoder(), capacity = 256 * 1024;
  const text = (value, limit) => typeof value === 'string' && encoder.encode(value).length <= limit && !/[\x00-\x1f\x7f]/.test(value);
  function fingerprint(value) {
    if (!/^SHA256:[A-Za-z0-9+/]{43}$/.test(value)) return false;
    try { return btoa(atob(value.slice(7) + '=')).replace(/=+$/, '') === value.slice(7); } catch { return false; }
  }
  function normalize(value) {
    if (value.shell === 'powershell') {
      const result = {id:value.id || crypto.randomUUID(),name:(value.name || '').trim(),shell:'powershell'};
      if (!text(result.id,80) || !result.id || !text(result.name,80) || !result.name) throw new Error('请填写连接名称。');
      return result;
    }
    if (value.shell !== undefined && value.shell !== null) throw new Error('连接方式无效。');
    const result = {id:value.id || crypto.randomUUID(), name:(value.name || '').trim(), host:(value.host || '').trim(),
      port:Number(value.port), username:(value.username || '').trim(), authentication:value.authentication,
      password:value.password || '',
      fingerprint:value.fingerprint || '', remember:value.remember === true};
    if (!text(result.id, 80) || !result.id || !text(result.name, 80) || !result.name || !text(result.host, 253) || !result.host || /[\s/\\?#@]/.test(result.host)
      || !Number.isInteger(result.port) || result.port < 1 || result.port > 65535 || !text(result.username, 256) || !result.username
      || !['password','privateKey'].includes(result.authentication)
      || typeof result.password !== 'string' || encoder.encode(result.password).length > 4096
      || (result.fingerprint !== '' && !fingerprint(result.fingerprint))) throw new Error('请检查连接名称、主机、端口、账号和认证信息。');
    if (result.authentication === 'privateKey') {
      if (typeof value.privateKeyPath !== 'string' || !value.privateKeyPath || !text(value.privateKeyPath,2048) ||
          typeof value.privateKeyPassphrase !== 'string' || encoder.encode(value.privateKeyPassphrase).length > 4096) throw new Error('设备私钥路径或口令无效。');
      result.privateKeyPath=value.privateKeyPath; result.privateKeyPassphrase=value.privateKeyPassphrase;
    }
    return result;
  }
  function passwordEntries(value) {
    if (value === undefined) return undefined;
    if (!Array.isArray(value) || value.length > 128 || value.some(x => !x || typeof x.id !== 'string' || !x.id || typeof x.password !== 'string' || encoder.encode(x.password).length>4096 || !x.target || typeof x.target.connectionID !== 'string') || new Set(value.map(x=>x.id)).size!==value.length) throw new Error('账号密码备份格式无效。');
    return value;
  }
  function storageKey(scope) { return 'sora.terminal.connections.v1.' + encodeURIComponent(JSON.stringify([location.origin, scope.account, scope.agentID])); }
  function load(scope) {
    const raw = localStorage.getItem(storageKey(scope));
    if (!raw) return {version:1, connections:[], defaultID:null};
    const saved = JSON.parse(raw);
    if (saved.version !== 1 || !Array.isArray(saved.connections) || saved.connections.length > 32) throw new Error('本地终端连接格式无效。');
    const connections = saved.connections.map(normalize);
    if (new Set(connections.map(x=>x.id)).size !== connections.length || (saved.defaultID !== null && !connections.some(x=>x.id===saved.defaultID))) throw new Error('本地终端连接格式无效。');
    const accountPasswords=passwordEntries(saved.accountPasswords);
    return {version:1, connections, defaultID:saved.defaultID,...(accountPasswords===undefined?{}:{accountPasswords})};
  }
  function save(scope, value, asDefault = false) {
    const connection = normalize(value), saved = load(scope), index = saved.connections.findIndex(x=>x.id===connection.id);
    const persisted = {...connection};
    if (!persisted.shell && !persisted.remember) persisted.password = '';
    if (index < 0) { if (saved.connections.length >= 32) throw new Error('每台设备最多保存 32 个连接。'); saved.connections.push(persisted); }
    else saved.connections[index] = persisted;
    if (asDefault || !saved.defaultID) saved.defaultID = connection.id;
    localStorage.setItem(storageKey(scope), JSON.stringify(saved));
    return connection;
  }
  function remove(scope, id) {
    const saved=load(scope); saved.connections=saved.connections.filter(x=>x.id!==id);
    if(saved.defaultID===id)saved.defaultID=saved.connections[0]?.id || null;
    localStorage.setItem(storageKey(scope), JSON.stringify(saved));
  }
  function exportBackup(scope) {
    const saved = load(scope);
    return {...saved, connections:saved.connections.map(item => item.shell ? {...item} : ({...item, password:item.remember ? item.password : ''}))};
  }
  function importBackup(scope, value) {
    if (!value || value.version !== 1 || !Array.isArray(value.connections) || value.connections.length > 32) throw new Error('终端备份格式无效。');
    const incoming = value.connections.map(item => {
      if (!item || typeof item.id !== 'string' || !item.id) throw new Error('终端备份连接 ID 无效。');
      const normalized = normalize(item);
      if (!normalized.shell && !normalized.remember) normalized.password = '';
      return normalized;
    });
    if (new Set(incoming.map(x => x.id)).size !== incoming.length || (value.defaultID !== null && !incoming.some(x => x.id === value.defaultID))) throw new Error('终端备份格式无效。');
    const local = load(scope), merged = new Map(local.connections.map(item => [item.id, item]));
    for (const item of incoming) merged.set(item.id, item);
    if (merged.size > 32) throw new Error('合并后超过当前设备最多 32 个连接的限制，本地配置未修改。');
    const incomingPasswords=passwordEntries(value.accountPasswords), passwords=new Map((local.accountPasswords || []).map(x=>[x.id,x]));
    for (const item of incomingPasswords || []) passwords.set(item.id,item);
    if (passwords.size > 128) throw new Error('合并后的账号密码超过上限，本地配置未修改。');
    localStorage.setItem(storageKey(scope), JSON.stringify({version:1, connections:[...merged.values()], defaultID:value.defaultID || local.defaultID || incoming[0]?.id || null,
      ...(incomingPasswords!==undefined||local.accountPasswords!==undefined?{accountPasswords:[...passwords.values()]}:{})}));
    return incoming.length;
  }
  const states = {powershell_denied:'未获得本机终端授权，请检查 Sora 管理登录及版本。', powershell_failed:'本机 PowerShell 启动或运行失败，请检查设备上的 Windows PowerShell 和伪控制台。',
    agent_offline:'设备当前离线。', ssh_unsupported:'该设备尚不支持终端协议 2。', ssh_busy:'当前设备已有 8 个终端，请先断开一个会话。',
    ssh_unavailable:'终端通道暂不可用。', ssh_invalid_login:'SSH 连接参数无效。', ssh_host_key_mismatch:'主机指纹已改变，连接已中止。请核实主机身份后编辑连接。',
    ssh_authentication_failed:'SSH 认证失败，请检查账号和密码。', ssh_failed:'SSH 连接失败，请检查目标地址及 SSH 服务。', ssh_ended:'远端 Shell 已结束。'};
  class Session {
    constructor({agentID, csrf, connection, columns, rows, probe=false, onState, onOutput}) {
      this.local=connection.shell==='powershell';
      if(this.local&&probe)throw new Error('本机 PowerShell 不支持 SSH 测试。');
      this.connection=this.local?{shell:'powershell'}:normalize(connection); this.onState=onState; this.onOutput=onOutput; this.probe=probe;
      if (!this.local&&this.connection.authentication==='password'&&!this.connection.password) throw new Error('请输入本次连接的 SSH 密码。');
      this.state='connecting'; this.queue=[]; this.queued=0; this.size={columns,rows}; this.disposed=false;
      const url=new URL('/consilium/api/agents/'+encodeURIComponent(agentID)+'/terminal', location.origin);
      url.protocol=url.protocol==='https:'?'wss:':'ws:';
      this.socket=new WebSocket(url.href); this.socket.binaryType='arraybuffer';
      this.deadline=setTimeout(()=>this.fail('终端连接超时。'),25000);
      this.socket.onopen=()=>{ if(!this.disposed)this.socket.send(JSON.stringify({csrfToken:csrf})); };
      this.socket.onmessage=event=>this.receive(event.data);
      this.socket.onerror=()=>this.fail('终端传输失败，请检查 Sora 登录状态、服务端版本和网络。');
      this.socket.onclose=()=>{if(!this.disposed && !['trust','tested','closed','failed'].includes(this.state))this.fail('终端连接已断开。');};
    }
    setState(state, message, offered) { this.state=state; this.onState?.(state,message,offered); }
    receive(data) {
      if(this.disposed)return;
      if(data instanceof ArrayBuffer) {
        if(this.state!=='ready'||data.byteLength>4096){this.fail('终端输出格式无效。');return;}
        this.onOutput?.(new Uint8Array(data));return;
      }
      if(typeof data!=='string'||encoder.encode(data).length>65536){this.fail('终端消息格式无效。');return;}
      if(data==='terminal_transport_ready'&&this.state==='connecting'&&!this.loginSent){
        this.loginSent=true;
        if(this.local){this.socket.send(JSON.stringify({shell:'powershell',...this.size}));return;}
        const {host,port,username,password,fingerprint,authentication,privateKeyPath,privateKeyPassphrase}=this.connection;
        this.socket.send(JSON.stringify({host,port,username,authentication,password,fingerprint,...this.size,probe:this.probe,
          ...(authentication==='privateKey'?{privateKeyPath,privateKeyPassphrase}:{})}));return;
      }
      if(this.local){
        if(data==='powershell_ready'&&this.loginSent&&this.state==='connecting'){clearTimeout(this.deadline);this.setState('ready','已连接');return;}
        if(data==='powershell_ended'&&this.state==='ready'){this.setState('closed','本机 PowerShell 已结束。');this.socket.close();return;}
        this.fail(states[data]||'本机终端返回了无效状态。');return;
      }
      if(data==='ssh_ready'&&this.loginSent&&this.state==='connecting'&&!this.probe&&this.connection.fingerprint){clearTimeout(this.deadline);this.setState('ready','已连接');return;}
      if(data==='ssh_tested'&&this.loginSent&&this.state==='connecting'&&this.probe&&this.connection.fingerprint){clearTimeout(this.deadline);this.setState('tested','连接测试成功，未启动 Shell。');this.socket.close();return;}
      if(data==='ssh_ended'&&this.state==='ready'){clearTimeout(this.deadline);this.setState('closed','远端 Shell 已结束。');this.socket.close();return;}
      if(this.loginSent&&this.state==='connecting'&&!this.connection.fingerprint){
        try {const offer=JSON.parse(data);if(offer.type==='ssh_host_key'&&fingerprint(offer.fingerprint)){clearTimeout(this.deadline);this.setState('trust','请确认目标主机指纹。',offer.fingerprint);this.socket.close();return;}}catch{}
      }
      this.fail(states[data]||'终端返回了无效状态。');
    }
    send(bytes) {
      if(this.state!=='ready'||this.disposed) return false;
      if(this.queued+this.socket.bufferedAmount+bytes.byteLength>capacity)throw new Error('终端输入队列已满，本次输入尚未发送，请稍后重试。');
      for(let i=0;i<bytes.byteLength;i+=4096){const chunk=bytes.slice(i,i+4096);this.queue.push(chunk);this.queued+=chunk.byteLength;}
      this.flush();return true;
    }
    flush() {
      clearTimeout(this.pump);
      if(this.state!=='ready'||this.disposed)return;
      if(this.resizePending&&this.socket.bufferedAmount<65536){this.socket.send(JSON.stringify(this.size));this.resizePending=false;}
      while(this.queue.length&&this.socket.bufferedAmount<65536){const chunk=this.queue.shift();this.queued-=chunk.byteLength;this.socket.send(chunk);}
      if(this.queue.length||this.resizePending)this.pump=setTimeout(()=>this.flush(),10);
    }
    resize(columns,rows) {
      if(!Number.isInteger(columns)||!Number.isInteger(rows)||columns<2||columns>1000||rows<2||rows>1000)return;
      this.size={columns,rows};this.resizePending=true;this.flush();
    }
    fail(message){if(this.disposed)return;clearTimeout(this.deadline);clearTimeout(this.pump);this.queue=[];this.queued=0;this.setState('failed',message);this.socket.close();}
    close(){if(this.disposed)return;this.disposed=true;clearTimeout(this.deadline);clearTimeout(this.pump);this.queue=[];this.queued=0;this.connection.password='';this.connection.privateKeyPassphrase='';this.socket.close();}
  }
  window.hakoTerminalLocal={normalize,fingerprint,load,save,remove,storageKey,Session,exportBackup,importBackup};
})();
