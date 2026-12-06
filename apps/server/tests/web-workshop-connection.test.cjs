const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');
const {webcrypto} = require('node:crypto');
const config = {name:'执行电脑', address:'https://workshop.example.test', appId:'code-home', token:'private-fixture-token'};
function fixture() {
  const storage = new Map(), requests = [];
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
  await assert.rejects(f.client.connect(), /电脑已改变/);
  f.client.close();
  f.reply(frame => ({kind:'result',id:'wrong-id',result:{}}));
  await assert.rejects(f.client.connect(), /请求不匹配/);
});
