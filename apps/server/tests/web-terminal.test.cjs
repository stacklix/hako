const {test}=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm'), {readFileSync}=require('node:fs'), {webcrypto}=require('node:crypto');
const source=readFileSync(new URL('../internal/server/web/terminal-connection.js',`file://${__filename}`),'utf8');
const pinned='SHA256:'+Buffer.alloc(32).toString('base64').replace(/=+$/,'');
const config={name:'测试 SSH',host:'127.0.0.1',port:22,username:'developer',authentication:'password',password:'fixture-password',fingerprint:pinned,remember:false};
function fixture(){
  const storage=new Map(), sockets=[];
  class Socket {
    constructor(url){this.url=url;this.sent=[];this.bufferedAmount=0;sockets.push(this);}
    send(value){this.sent.push(value);}close(){this.closed=true;}
  }
  const context=vm.createContext({window:{},location:{origin:'https://sora.invalid'},URL,crypto:webcrypto,TextEncoder,Uint8Array,ArrayBuffer,WebSocket:Socket,
    atob,btoa,setTimeout,clearTimeout,localStorage:{getItem:k=>storage.get(k),setItem:(k,v)=>storage.set(k,v)}});
  vm.runInContext(source,context);
  return {client:context.window.hakoTerminalLocal,storage,sockets};
}
test('local connections are isolated by account/device and only explicitly remembered secrets persist',()=>{
  const f=fixture(),scope={account:'one',agentID:'PC'};
  const ephemeral=f.client.save(scope,config,true);
  assert.equal(ephemeral.password,'fixture-password');assert.equal(f.sockets.length,0);
  assert.equal(f.client.load(scope).connections[0].password,'');
  assert.equal(f.client.load({account:'two',agentID:'PC'}).connections.length,0);
  assert.equal(f.client.load({account:'one',agentID:'other'}).connections.length,0);
  f.client.save(scope,{...ephemeral,remember:true});
  assert.equal(f.client.load(scope).connections[0].password,'fixture-password');
  f.client.remove(scope,ephemeral.id);assert.equal(f.client.load(scope).defaultID,null);
});
test('invalid saved data is reported without overwriting browser configuration',()=>{
  const f=fixture(),scope={account:'one',agentID:'PC'},key=f.client.storageKey(scope);
  f.storage.set(key,'{"version":99,"connections":[]}');assert.throws(()=>f.client.load(scope));assert.equal(f.storage.get(key),'{"version":99,"connections":[]}');
  for(const invalid of [{host:'host/path'},{host:'x\nx'},{port:0},{username:''},{fingerprint:'SHA256:wrong'},{authentication:'unknown'},{authentication:'privateKey'}])assert.throws(()=>f.client.normalize({...config,...invalid}));
});
test('local PowerShell uses CSRF and a dedicated credential-free handshake',()=>{
  const f=fixture();
  const session=new f.client.Session({agentID:'PC',csrf:'test',connection:{shell:'powershell'},columns:80,rows:24});
  const socket=f.sockets[0];
  socket.onopen();
  assert.deepEqual(JSON.parse(socket.sent[0]),{csrfToken:'test'});
  socket.onmessage({data:'terminal_transport_ready'});
  assert.deepEqual(JSON.parse(socket.sent[1]),{shell:'powershell',columns:80,rows:24});
  socket.onmessage({data:'powershell_ready'});
  assert.equal(session.state,'ready');
  session.send(new Uint8Array([3]));
  assert.deepEqual(Array.from(socket.sent[2]),[3]);
  socket.onmessage({data:'powershell_ended'});
  assert.equal(session.state,'closed');
  assert.equal(f.storage.size,0);
  assert.throws(()=>f.client.normalize({shell:'powershell'}));
});

test('native backup records retain PowerShell, device private keys and account-password metadata',()=>{
  const f=fixture(), scope={account:'owner',agentID:'PC'};
  const power={id:'native-power',name:'PowerShell',shell:'powershell'};
  const key={...config,id:'native-key',authentication:'privateKey',password:'',privateKeyPath:'~/.ssh/fixture-key',privateKeyPassphrase:'fixture-key-password'};
  const accountPasswords=[{id:'account-password',target:{connectionID:'native-key',host:'example.invalid',port:22,username:'fixture',fingerprint:''},password:'fixture-account-password'}];
  f.client.importBackup(scope,{version:1,connections:[power,key],defaultID:power.id,accountPasswords});
  const backup=f.client.exportBackup(scope);
  assert.equal(backup.connections[0].shell,'powershell');
  assert.equal(backup.connections[1].privateKeyPath,key.privateKeyPath);
  assert.equal(backup.connections[1].privateKeyPassphrase,key.privateKeyPassphrase);
  assert.equal(backup.accountPasswords[0].password,accountPasswords[0].password);
  const session=new f.client.Session({agentID:'PC',csrf:'fixture',connection:key,columns:80,rows:24});
  const socket=f.sockets[0];socket.onopen();socket.onmessage({data:'terminal_transport_ready'});
  const login=JSON.parse(socket.sent[1]);
  assert.equal(login.authentication,'privateKey');assert.equal(login.privateKeyPath,key.privateKeyPath);
  session.close();
  assert.equal(session.connection.privateKeyPassphrase,'');
});
test('browser terminal uses same-origin cookie WebSocket and CSRF first frame, with raw input and resize',()=>{
  const f=fixture(),states=[],output=[];
  const session=new f.client.Session({agentID:'PC',csrf:'fixture-csrf',connection:config,columns:80,rows:24,onState:(...s)=>states.push(s),onOutput:b=>output.push(b)});
  try{
    const socket=f.sockets[0];assert.equal(socket.url,'wss://sora.invalid/consilium/api/agents/PC/terminal');
    assert.ok(!socket.url.includes('fixture-'));socket.onopen();assert.deepEqual(JSON.parse(socket.sent[0]),{csrfToken:'fixture-csrf'});
    assert.equal(socket.sent.length,1);socket.onmessage({data:'terminal_transport_ready'});
    const login=JSON.parse(socket.sent[1]);assert.equal(login.authentication,'password');assert.equal(login.password,'fixture-password');assert.equal(login.probe,false);assert.equal(login.columns,80);assert.ok(!('privateKeyPath' in login)&&!('privateKeyPassphrase' in login));
    socket.onmessage({data:'ssh_ready'});assert.equal(session.state,'ready');
    session.send(new TextEncoder().encode('echo 中文\r'));assert.equal(new TextDecoder().decode(socket.sent[2]),'echo 中文\r');
    session.resize(100,40);assert.deepEqual(JSON.parse(socket.sent[3]),{columns:100,rows:40});
    socket.onmessage({data:new Uint8Array([27,91,51,49,109]).buffer});assert.deepEqual([...output[0]],[27,91,51,49,109]);
    socket.onmessage({data:'ssh_ended'});assert.equal(session.state,'closed');
  }finally{session.close();}
});
test('first-contact trust never authenticates twice without confirmation, disconnect never recreates a shell',()=>{
  const f=fixture(),offers=[];
  const session=new f.client.Session({agentID:'PC',csrf:'csrf',connection:{...config,fingerprint:''},columns:80,rows:24,onState:(state,message,key)=>offers.push([state,key])});
  try{
    const socket=f.sockets[0];socket.onopen();socket.onmessage({data:'terminal_transport_ready'});
    socket.onmessage({data:JSON.stringify({type:'ssh_host_key',fingerprint:pinned})});socket.onclose();
    assert.equal(session.state,'trust');assert.equal(f.sockets.length,1);assert.equal(offers[0][1],pinned);assert.equal(socket.sent.length,2);
  }finally{session.close();}
});
test('input admission is atomic and queues clear on failure instead of replaying commands',()=>{
  const f=fixture(),session=new f.client.Session({agentID:'PC',csrf:'csrf',connection:config,columns:80,rows:24,onState(){}});
  try{
    const socket=f.sockets[0];socket.onopen();socket.onmessage({data:'terminal_transport_ready'});socket.onmessage({data:'ssh_ready'});
    const before=socket.sent.length;assert.throws(()=>session.send(new Uint8Array(262145)));assert.equal(socket.sent.length,before);
    socket.bufferedAmount=65536;session.send(new TextEncoder().encode('never replay\r'));assert.ok(session.queued>0);
    socket.onclose();assert.equal(session.state,'failed');assert.equal(session.queued,0);assert.equal(f.sockets.length,1);
  }finally{session.close();}
});
test('fingerprint mismatch and out-of-order readiness fail without altering trusted configuration',()=>{
  for(const control of ['ssh_host_key_mismatch','ssh_ready']){
    const f=fixture(),scope={account:'one',agentID:'PC'},saved=f.client.save(scope,{...config,remember:true});
    const session=new f.client.Session({agentID:'PC',csrf:'csrf',connection:saved,columns:80,rows:24,onState(){}});
    try{
      const socket=f.sockets[0];socket.onopen();
      if(control!=='ssh_ready')socket.onmessage({data:'terminal_transport_ready'});
      socket.onmessage({data:control});assert.equal(session.state,'failed');assert.equal(socket.closed,true);
      assert.equal(f.client.load(scope).connections[0].fingerprint,pinned);assert.equal(f.sockets.length,1);
    }finally{session.close();}
  }
});
