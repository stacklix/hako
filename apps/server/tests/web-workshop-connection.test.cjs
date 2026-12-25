const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');
const {webcrypto} = require('node:crypto');
const config = {name:'执行电脑', address:'https://workshop.example.test', appId:'code-home', token:'private-fixture-token'};
function fixture(storage = new Map()) {
  const requests = [], grants = new Map();
  const store = key => key.startsWith('hako.workshop.grant.') ? grants : storage;
  for (const [address, appId, computerId] of [[config.address,config.appId,'computer-A'],['https://second.example.test','other-app','computer-B']]) {
    grants.set('hako.workshop.grant.v1.' + JSON.stringify([address+'/',appId]), JSON.stringify({key:'A'.repeat(64),computerId}));
  }
  let reply = frame => ({kind:'result',id:frame.id,result:frame.method === 'connection.open' ? {protocol:'hako.workshop/1',computerId:'computer-A'} : {ok:true}});
  let events;
  const context = vm.createContext({window:{}, URL, crypto:webcrypto, AbortController, TextEncoder, location:{origin:"https://fixture.invalid"}, TextDecoder, Blob, Uint8Array, setTimeout, clearTimeout,
    localStorage:{getItem:key => store(key).get(key), setItem:(key,value) => store(key).set(key,value), removeItem:key => store(key).delete(key)},
    fetch:async (url, options) => {
      requests.push({url:String(url), options});
      if (new URL(url).pathname.endsWith('/events')) return events(options);
      return new Response(JSON.stringify(reply(JSON.parse(options.body))), {headers:{'Content-Type':'application/json'}});
    }
  });
  vm.runInContext(readFileSync(new URL('../internal/server/web/workshop-connection.js', `file://${__filename}`),'utf8'), context);
  return {grants, client:context.window.hakoWorkshopConnection, storage, requests, context,
    reply:value => reply = value, events:value => events = value};
}
test('connection settings remain in local browser storage and enforce HTTPS credential-free URLs', async () => {
  const f = fixture();
  assert.equal(f.client.load(), null);
  const saved = f.client.save(config);
  assert.equal(f.requests.length, 0, 'Saving never sends credentials to the backend');
  assert.equal(f.client.load().token, config.token);
  assert.equal(f.client.load().id, saved.id);
  for (const address of ['http://example.test', 'https://user:password@example.test', 'https://example.test?token=secret', 'https://example.test#secret']) {
    assert.throws(() => f.client.save({...config,address}));
  }
  await f.client.test(config);
  assert.equal(f.requests.length, 1);
  assert.equal(f.requests[0].url, 'https://workshop.example.test/workshop/v1/browser');
  assert.equal(f.requests[0].options.credentials, 'omit');
  assert.equal(f.requests[0].options.redirect, 'error');
  assert.equal(f.requests[0].options.headers['X-App-Token'], config.token);
  assert.ok(!f.requests[0].url.includes(config.token));
  f.client.forget(); assert.equal(f.storage.size,0);
});
test('browser activity is opt-in on signed requests and never carries over to reconnects', async () => {
  const f = fixture(), saved = f.client.save(config);
  await f.client.connect();
  await f.client.call(saved.id, 'history.read', {}, true);
  await f.client.call(saved.id, 'history.read', {});
  await f.client.test(config);
  await f.client.connect();
  assert.deepEqual(f.requests.map(r => JSON.parse(r.options.body).userInitiated), [false,true,false,true,false]);
  for (const {options} of f.requests) assert.ok(options.headers['X-Content-SHA256']);
});
test('direct requests are tied to the selected computer and uncertain writes are never replayed', async () => {
  const f = fixture(), saved = f.client.save(config);
  await f.client.connect();
  assert.equal((await f.client.call(saved.id, 'applications.list', {})).ok, true);
  assert.equal(f.requests.at(-1).options.headers['X-Workshop-Computer-Id'], 'computer-A');
  assert.throws(() => f.client.call('other-profile', 'turn.start', {}));
  f.context.fetch = async (url, options) => { f.requests.push({url:String(url),options}); throw new TypeError('fixture'); };
  const before = f.requests.length;
  await assert.rejects(f.client.call(saved.id, 'turn.start', {requestId:'stable-id'}));
  assert.equal(f.requests.length, before + 1);
});
test('event stream decodes fragmented UTF-8 and closing a stream cancels its network request', async () => {
  const f = fixture(), saved = f.client.save(config);
  await f.client.connect();
  let controller, signal;
  f.events = undefined;
  // Replace fetch only after the handshake so the stream exercises the real adapter.
  f.context.fetch = async (url, options) => {
    signal = options.signal;
    return new Response(new ReadableStream({start(value) { controller = value; }}), {headers:{'Content-Type':'text/event-stream'}});
  };
  const source = f.client.watch(saved.id, 'operation', 12), received = [];
  source.onmessage = event => received.push(JSON.parse(event.data));
  for (let i=0; !signal && i<100; i++) await new Promise(resolve => setTimeout(resolve, 2));
  const bytes = new TextEncoder().encode(': keepalive\n\ndata: {"kind":"event","result":{"text":"中文回复"}}\n\n');
  for (const byte of bytes) controller.enqueue(Uint8Array.of(byte));
  await new Promise(setImmediate);
  assert.equal(received[0].result.text, '中文回复');
  source.close(); assert.equal(signal.aborted,true);
  controller.close();
});
test('identity changes and bad handshakes cannot silently select a different execution computer', async () => {
  const f = fixture(); f.client.save(config); await f.client.connect();
  f.reply(frame => ({kind:'result',id:frame.id,result:{protocol:'hako.workshop/1',computerId:'computer-B'}}));
  const changed = await f.client.connect(); assert.equal(changed[0].online, false); assert.match(changed[0].error, /电脑已改变/);
  f.client.close();
  f.reply(frame => ({kind:'result',id:'wrong-id',result:{}}));
  const bad = await f.client.connect(); assert.equal(bad[0].online, false); assert.match(bad[0].error, /请求不匹配/);
});


test('multiple saved profiles switch independently and preserve per-computer identity', async () => {
  const f = fixture(), first = f.client.save(config);
  await f.client.connect();
  const second = f.client.save({...config, name:'第二台', address:'https://second.example.test', appId:'other-app'});
  assert.notEqual(first.id,second.id); assert.equal(f.client.list().length, 2);
  f.reply(frame => ({kind:'result',id:frame.id,result:frame.method === 'connection.open' ? {protocol:'hako.workshop/1',computerId:'computer-B'} : {ok:true}}));
  let connected = await f.client.connect(); assert.equal(connected.find(item => item.id === second.id).online, true);
  f.client.select(first.id);
  f.reply(frame => ({kind:'result',id:frame.id,result:frame.method === 'connection.open' ? {protocol:'hako.workshop/1',computerId:'computer-A'} : {ok:true}}));
  connected = await f.client.connect(); assert.equal(connected.find(item => item.id === first.id).online, true);
  assert.throws(() => f.client.call(second.id,'applications.list',{}));
  f.client.forget(first.id); assert.equal(f.client.list().length, 1); assert.equal(f.client.load().id, second.id);
});

test('an existing single connection appears automatically and survives adding connections and reloading', async () => {
  const key = 'hako.workshop.connection.v1';
  const original = JSON.stringify({...config, id:'existing-computer'});
  const storage = new Map([[key, original]]), f = fixture(storage);
  assert.deepEqual(Array.from(f.client.list(), item => item.id), ['existing-computer']);
  assert.equal(f.client.load().id, 'existing-computer');
  assert.equal(storage.get(key), original, 'Reading the existing connection does not rewrite credentials');
  assert.equal(storage.size, 1, 'No import marker or duplicate record is created');
  assert.equal(f.requests.length, 0);
  const connected = await f.client.connect();
  assert.equal(connected[0].online, true);
  assert.equal(f.requests[0].options.headers['X-App-Token'], config.token);

  const added = f.client.save({...config, name:'第二台', address:'https://second.example.test'});
  assert.equal(storage.get(key), original, 'Adding a connection preserves the existing record');
  const refreshed = fixture(storage);
  assert.equal(refreshed.client.list().length, 2);
  assert.equal(refreshed.client.load().id, added.id);
  refreshed.client.select('existing-computer');
  const again = fixture(storage);
  assert.equal(again.client.load().id, 'existing-computer');
  assert.equal(again.client.load().token, config.token);
  again.client.forget(added.id);
  assert.equal(again.client.list().length, 1);
  assert.equal(storage.get(key), original);
});

for (const status of [401, 403]) {
  test(`HTTP ${status} on events suspends requests and handshakes until explicit reconnect`, async () => {
    const f = fixture(), saved = f.client.save(config);
    await f.client.connect();
    const failures = [];
    f.client.onAuthFailure = (id, error) => failures.push([id, error.status]);
    f.events(() => new Response(null, {status}));
    const source = status === 401 ? f.client.watchNotifications(saved.id) : f.client.watch(saved.id, 'operation', 2);
    const failure = await new Promise(resolve => { source.onerror = resolve; });
    assert.equal(failure.status, status);
    assert.deepEqual(failures, [[saved.id, status]]);
    assert.equal((await f.client.connect())[0].online, false);
    assert.throws(() => f.client.watchNotifications(saved.id), {status});
    assert.throws(() => f.client.call(saved.id, 'applications.list', {}), {status});
    assert.equal(f.requests.length, 2);
    f.client.close();
    assert.equal((await f.client.connect())[0].online, true);
    assert.equal(f.requests.length, 3);
  });
}

test('a rejected draft test and transient event errors do not suspend a working profile', async () => {
  const f = fixture(), saved = f.client.save(config);
  await f.client.connect();
  const fetch = f.context.fetch;
  f.context.fetch = async () => new Response(null, {status:403});
  await assert.rejects(f.client.test(config), {status:403});
  f.context.fetch = fetch;
  f.events(() => new Response(null, {status:503}));
  const source = f.client.watchNotifications(saved.id);
  const failure = await new Promise(resolve => { source.onerror = resolve; });
  assert.match(failure.message, /503/);
  assert.equal(f.client.authFailure, null);
  assert.equal((await f.client.connect())[0].online, true);
});

test('authentication failure on the first handshake stops auto-connect until the profile is saved', async () => {
  const f = fixture(), saved = f.client.save(config);
  const fetch = f.context.fetch;
  let count = 0;
  f.context.fetch = async () => { count++; return new Response(null, {status:401}); };
  assert.match((await f.client.connect())[0].error, /401/);
  assert.equal((await f.client.connect())[0].online, false);
  assert.equal(count, 1);
  f.context.fetch = fetch;
  f.client.save({...saved, token:'new-fixture'});
  assert.equal((await f.client.connect())[0].online, true);
});

test('notification subscriptions use a dedicated stream without operation cursor fields', async () => {
  const f = fixture(), saved = f.client.save(config);
  await f.client.connect();
  let body, stream;
  f.events(options => { body = JSON.parse(options.body); return new Response(new ReadableStream({start(controller) { stream = controller; }}), {headers:{'Content-Type':'text/event-stream'}}); });
  const source = f.client.watchNotifications(saved.id);
  for (let i=0; !body && i<100; i++) await new Promise(resolve => setTimeout(resolve, 2));
  assert.deepEqual(body,{notifications:true});
  source.close(); stream.close();
});

test('pairing verifies the receipt, signs the body and excludes the grant from backups', async () => {
  const {createHash, createHmac, createCipheriv, randomBytes} = require('node:crypto'), f = fixture();
  f.grants.clear();
  await assert.rejects(f.client.test(config), /配对码/);
  assert.equal(f.requests.length, 0);
  const code = 'GH12-JK34';
  for (const invalid of ['1234ABCD'.repeat(4), 'ABCD-123', 'ABC$-1234']) {
    await assert.rejects(f.client.pair(config,invalid), /8 位/);
  }
  assert.equal(f.requests.length, 0);
  const key = createHash('sha256').update('hako-workshop-v1:' + code.replace('-', '')).digest();
  const mac = text => createHmac('sha256', key).update(text).digest('hex').toUpperCase();
  const grant = Buffer.alloc(32, 0x72);
  let valid = false, tampered = false;
  f.context.fetch = async (url, options) => {
    const pairing = url.pathname.endsWith('/pair'), activeKey = pairing ? key : grant;
    const h = options.headers, [time, id, signature] = h['X-Workshop-Auth'].split('.'), nonce = time+'.'+id;
    const digest = options.body ? createHash('sha256').update(options.body).digest('hex').toUpperCase() : '';
    assert.equal(h['X-Workshop-Grant'], createHash('sha256').update(activeKey).digest('hex').slice(0,32).toUpperCase());
    assert.equal(h['X-Content-SHA256'] || '', digest);
    const text = ['workshop-v1',nonce,'POST',url.pathname,h['X-Workshop-Computer-Id'] || '',digest,f.context.location.origin].join('\n');
    assert.equal(signature, createHmac('sha256', activeKey).update(text).digest('hex').toUpperCase());
    if (pairing) {
      const iv = randomBytes(12), cipher = createCipheriv('aes-256-gcm', key, iv);
      cipher.setAAD(Buffer.from('hako-agent-lan-v1:workshop-pair:' + nonce + ':PC'));
      const bytes = Buffer.concat([iv, cipher.update(grant), cipher.final(), cipher.getAuthTag()]);
      if (tampered) bytes[bytes.length-1] ^= 1;
      const wrapped = bytes.toString('hex').toUpperCase();
      return Response.json({computerId:'PC',grant:wrapped,proof:valid ? mac('paired\n'+nonce+'\nPC\n'+wrapped) : 'bad'});
    }
    assert.equal(h['X-Workshop-Computer-Id'], 'PC');
    return Response.json({id:JSON.parse(options.body).id,kind:'result',result:{protocol:'hako.workshop/1',computerId:'PC'}});
  };
  await assert.rejects(f.client.pair(config,code), /回执/);
  assert.equal(f.grants.size, 0);
  valid = true;
  tampered = true;
  await assert.rejects(f.client.pair(config,code), /回执/);
  assert.equal(f.grants.size, 0);
  tampered = false;
  await f.client.pair(config, " gh12 - jk34 ");
  assert.ok([...f.grants.values()].every(raw => !raw.includes(key.toString('hex').toUpperCase())));
  f.client.save(config);
  await f.client.test(config);
  assert.ok(!JSON.stringify(f.client.exportBackup()).includes(grant.toString('hex').toUpperCase()));
  f.client.forget();
  assert.equal(f.grants.size, 0);
});
