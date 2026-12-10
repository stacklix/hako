const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {webcrypto} = require('node:crypto');
const vm = require('node:vm');
const web = new URL('../internal/server/web/', `file://${__filename}`);
function worker() {
  let reply;
  const context = vm.createContext({crypto:webcrypto, WebAssembly, Uint8Array, Uint32Array, Int32Array, ArrayBuffer, DataView,
    TextEncoder, TextDecoder, atob, btoa, setTimeout, clearTimeout, self:{postMessage:message => {reply = message;}},
    importScripts:name => vm.runInContext(readFileSync(new URL(name.split('/').pop(), web),'utf8'), context)});
  vm.runInContext(readFileSync(new URL('connection-backup-worker.js',web),'utf8'), context);
  return async data => { reply = null; await context.self.onmessage({data:structuredClone(data)}); if (reply.error) throw new Error(reply.error); return reply.result; };
}
test('actual Argon2id/AES-GCM worker encrypts, randomizes and authenticates passwords and scope', async () => {
  const run = worker(), config = {version:1,connections:[{id:'one',token:'secret-token',password:'ssh-secret'}],defaultID:'one'};
  const context = {owner:'owner',kind:'workshop',scope:'all',password:'备份密码 with spaces '};
  const first = await run({...context,operation:'encrypt',payload:config});
  const second = await run({...context,operation:'encrypt',payload:config});
  assert.notEqual(first.salt,second.salt); assert.notEqual(first.nonce,second.nonce); assert.notEqual(first.ciphertext,second.ciphertext);
  assert.ok(!JSON.stringify(first).includes('secret-token'));
  assert.deepEqual(JSON.parse(JSON.stringify(await run({...context,operation:'decrypt',envelope:first}))),config);
  await assert.rejects(run({...context,password:'wrong',operation:'decrypt',envelope:first}), /密码错误/);
  await assert.rejects(run({...context,scope:'PC',kind:'terminal',operation:'decrypt',envelope:first}), /不匹配/);
  const corrupt = {...first,ciphertext:Buffer.from(Buffer.from(first.ciphertext,'base64').map((x,i)=>i===0?x^1:x)).toString('base64')};
  await assert.rejects(run({...context,operation:'decrypt',envelope:corrupt}), /密码错误/);
  const changedHeader = {...first,salt:second.salt};
  await assert.rejects(run({...context,operation:'decrypt',envelope:changedHeader}), /密码错误/);
  await assert.rejects(run({...context,operation:'decrypt',envelope:{...first,kdfParams:{...first.kdfParams,memoryKiB:2**30}}}), /不匹配/);
});

function localClient(file) {
  const storage = new Map();
  const context = vm.createContext({window:{},location:{origin:'https://test.invalid'},URL,crypto:webcrypto,TextEncoder,TextDecoder,AbortController,setTimeout,clearTimeout,atob,btoa,
    localStorage:{getItem:key=>storage.get(key)??null,setItem:(key,value)=>storage.set(key,value),removeItem:key=>storage.delete(key)}});
  vm.runInContext(readFileSync(new URL(file,web),'utf8'),context);
  return {client:context.window[file.startsWith('workshop')?'hakoWorkshopConnection':'hakoTerminalLocal'],storage};
}
test('workshop pull overwrites complete matching records, preserves local-only IDs, validates before writing and never connects',()=>{
  const {client,storage} = localClient('workshop-connection.js');
  const item = {id:'same',name:'Old',address:'https://workshop.invalid/',appId:'app',token:'old-secret'};
  client.save(item);client.save({...item,id:'local-only'});
  client.importBackup({version:1,connections:[{...item,token:'new-secret'},{...item,id:'new'}],defaultID:'same'});
  assert.equal(client.list().length,3);assert.equal(client.load().token,'new-secret');
  const before = JSON.stringify([...storage]);
  for (const connections of [[{...item,token:'x'},{...item,id:'bad',address:'http://insecure.invalid'}],[item,item],[{...item,id:undefined}]]) {
    assert.throws(()=>client.importBackup({version:1,connections,defaultID:'same'}));
    assert.equal(JSON.stringify([...storage]),before);
  }
  client.importBackup({version:1,connections:[],defaultID:null});assert.equal(client.list().length,3);
});
test('terminal pull isolates devices, strips unremembered passwords, and writes only after full validation',()=>{
  const {client,storage} = localClient('terminal-connection.js'), scope={account:'owner',agentID:'PC'};
  const item = {id:'same',name:'Server',host:'127.0.0.1',port:22,username:'user',authentication:'password',password:'old',remember:true,fingerprint:''};
  client.save(scope,item);client.save(scope,{...item,id:'local-only'});client.save({...scope,agentID:'PC2'},item);
  client.importBackup(scope,{version:1,connections:[{...item,password:'new'},{...item,id:'new',remember:false,password:'temporary'}],defaultID:'same'});
  const saved = client.exportBackup(scope);
  assert.equal(saved.connections.length,3);assert.equal(saved.connections[0].password,'new');assert.equal(saved.connections[2].password,'');
  assert.equal(client.load({...scope,agentID:'PC2'}).connections[0].password,'old');
  const before = JSON.stringify([...storage]);
  assert.throws(()=>client.importBackup(scope,{version:1,connections:[item,{...item,id:'bad',port:0}],defaultID:'same'}));
  assert.equal(JSON.stringify([...storage]),before);
  const tooMany=Array.from({length:32},(_,i)=>({...item,id:'additional-'+i}));
  assert.throws(()=>client.importBackup(scope,{version:1,connections:tooMany,defaultID:null}),/32/);
  assert.equal(JSON.stringify([...storage]),before);
});

test('backup controller never reads before push and discards cancelled downloads or crypto results',async()=>{
  const calls=[],workers=[],statuses=[],restored=[];
  let download=null;
  class Worker {
    constructor(){workers.push(this);}
    postMessage(data){this.data=data;}
    terminate(){this.terminated=true;}
  }
  const context=vm.createContext({window:{isSecureContext:true,crypto:webcrypto,addEventListener(){},hakoDialogs:{password:async()=> 'new password'}},
    document:{getElementById:()=>({textContent:'owner'})},csrf:'session',Worker,AbortController,DOMException,setTimeout,clearTimeout,date:x=>x,
    api:async(path,method)=>{calls.push({path,method});return method==='GET'?await download:{updatedAt:'now'};}});
  vm.runInContext(readFileSync(new URL('connection-backup.js',web),'utf8'),context);
  const client=context.window.hakoConnectionBackup;
  const args={kind:'workshop',scope:'all',current:()=>true,snapshot:()=>({connections:[]}),restore:value=>{restored.push(value);return 0;},status:message=>statuses.push(message)};
  const saving=client.run({...args,operation:'save'});await new Promise(setImmediate);
  assert.equal(calls.length,0);
  assert.equal(workers[0].data.password,'new password');
  workers[0].onmessage({data:{result:{ciphertext:'opaque'}}});await saving;
  assert.deepEqual(calls.map(x=>x.method),['PUT']);assert.equal(workers[0].terminated,true);
  const cancelled=client.run({...args,operation:'save'});await new Promise(setImmediate);client.cancel();await cancelled;
  assert.equal(workers[1].terminated,true);assert.equal(calls.length,1);
  let finish;
  download=new Promise(resolve=>{finish=resolve;});
  const pulling=client.run({...args,operation:'pull'});await new Promise(setImmediate);client.cancel();
  finish({envelope:{ciphertext:'late'}});await pulling;
  assert.equal(workers.length,2);assert.equal(restored.length,0);
});
