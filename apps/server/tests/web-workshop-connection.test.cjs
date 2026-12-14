const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');
const {webcrypto} = require('node:crypto');
const config = {name:'执行电脑', address:'https://workshop.example.test', appId:'code-home', token:'private-fixture-token'};
function fixture(storage = new Map()) {
  const requests = [];
  let reply = frame => ({kind:'result',id:frame.id,result:frame.method === 'connection.open' ? {protocol:'hako.workshop/1',computerId:'computer-A'} : {ok:true}});
  let events;
  const context = vm.createContext({window:{}, URL, crypto:webcrypto, AbortController, TextDecoder, Blob, Uint8Array, setTimeout, clearTimeout,
    localStorage:{getItem:key => storage.get(key), setItem:(key,value) => storage.set(key,value), removeItem:key => storage.delete(key)},
    fetch:async (url, options) => {
      requests.push({url:String(url), options});
      if (new URL(url).pathname.endsWith('/events')) return events(options);
      return new Response(JSON.stringify(reply(JSON.parse(options.body))), {headers:{'Content-Type':'application/json'}});
    }
  });
  vm.runInContext(readFileSync(new URL('../internal/server/web/workshop-connection.js', `file://${__filename}`),'utf8'), context);
  return {client:context.window.hakoWorkshopConnection, storage, requests, context,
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
  await new Promise(setImmediate);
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

test('notification subscriptions use a dedicated stream without operation cursor fields', async () => {
  const f = fixture(), saved = f.client.save(config);
  await f.client.connect();
  let body, stream;
  f.events(options => { body = JSON.parse(options.body); return new Response(new ReadableStream({start(controller) { stream = controller; }}), {headers:{'Content-Type':'text/event-stream'}}); });
  const source = f.client.watchNotifications(saved.id);
  await new Promise(setImmediate);
  assert.deepEqual(body,{notifications:true});
  source.close(); stream.close();
});
