const assert = require('node:assert/strict');
const {test} = require('node:test');
const {readFileSync} = require('node:fs');
const {webcrypto, createHash} = require('node:crypto');
const vm = require('node:vm');
const prototypeRef = (path, title) => 'visualize' + JSON.stringify({path,...(title ? {title} : {})}) + '';

async function workshop(history = [{id:'old',kind:'item',role:'assistant',text:'已有内容'}], artifacts = [], storage = new Map(), options = {}) {
  const elements = new Map(), calls = [], sources = [], timers = [], intervals = [], observers = [], revoked = [], uploads = [], opened = [], notifications = [], documentEvents = {};
  const media = {matches:!!options.narrow, addEventListener(event, callback) { this.change = callback; }};
  class Element {
    constructor(tag = '') { this.tag = tag; this.children = []; this.events = {}; this.attributes = {}; this.value = ''; this.hidden = false; this.checked = false; this.classList = {add() {}}; this.scrollHeight = 100; this.clientHeight = 100; this.scrollTop = 0; }
    append(...items) { this.children.push(...items); }
    replaceChildren(...items) { this.children = items; }
    removeChild(item) {
      const index = this.children.indexOf(item);
      assert.notEqual(index,-1);
      this.children.splice(index,1);
    }
    insertBefore(item, before) {
      if (this.children.includes(item)) this.removeChild(item);
      const index = before === null ? this.children.length : this.children.indexOf(before);
      assert.notEqual(index,-1);
      this.children.splice(index,0,item);
    }
    setAttribute(key, value) { this.attributes[key] = value; }
    removeAttribute(key) { delete this.attributes[key]; }
    addEventListener(event, callback) { this.events[event] = callback; }
    setRangeText(value, start, end) { start ??= this.value.length; end ??= start; this.value = this.value.slice(0,start) + value + this.value.slice(end); this.selectionStart = this.selectionEnd = start + value.length; }
    dispatchEvent(event) { this.events[event.type]?.(event); }
    close() { this.open = false; }
    focus() { this.focused = true; }
    showModal() { this.open = true; }
  }
  const el = id => { if (!elements.has(id)) elements.set(id, new Element()); return elements.get(id); };
  const node = (tag, text, className) => Object.assign(new Element(tag), {textContent:text, className});
  const pc = 'PC', app = {id:'app',name:'hako',path:'C:\\Code\\hako', ...options.application}, thread = 'thread-1';
  let failSend = false, requests = 0;
  const context = vm.createContext({
    console, crypto:webcrypto, Event, Blob, Uint8Array, URL:class extends URL {
      static revokeObjectURL(url) { revoked.push(url); URL.revokeObjectURL(url); }
    }, btoa, atob, Map, Set, TextEncoder,
    IntersectionObserver:class {
      constructor(callback) { this.callback = callback; this.targets = new Set(); observers.push(this); }
      observe(target) { this.targets.add(target); }
      unobserve(target) { this.targets.delete(target); }
      disconnect() { this.targets.clear(); }
    },
    ResizeObserver:class { observe() {} },
    csrf:'token', $:el, node, localStorage:{getItem:key => storage.get(key) ?? null, setItem:(key,value) => storage.set(key,value)},
    action(text, fn, className) { const result = node('button', text, className); result.events.click = fn; return result; },
    document:{hidden:false, addEventListener(name, callback) { documentEvents[name] = callback; }, createElement:tag => tag === 'canvas' ? {getContext:() => ({fillRect() {}, drawImage() {}}), toBlob:callback => callback(new Blob(['compressed'], {type:'image/jpeg'}))} : node(tag), querySelectorAll:() => []},
    createImageBitmap:async () => ({width:100,height:100,close() {}}),
    window:{addEventListener() {}, open:(...args) => { opened.push(args); }, hakoDialogs:{confirm:async () => true,prompt:async () => null}, matchMedia:() => media},
    setInterval(callback, delay) { intervals.push({callback,delay}); }, clearTimeout() {}, setTimeout(callback) { timers.push(callback); },
    EventSource:class {
      constructor(url) { this.url = url; sources.push(this); }
      close() { this.closed = true; }
      emit(result) { this.onmessage({data:JSON.stringify({kind:'event', result})}); }
    },
    api:async (path, method, frame, passive) => {
      if (path === 'session') return {csrfToken:'token'};
      if (path === 'agents') return {agents:[{id:pc,name:'Windows',online:true,modules:{workshop:{version:1}}}]};
      if (path === 'agents/PC/modules/open') return {result:{module:'workshop',version:1,path:'/ws/workshop/client'}};
      calls.push({method:frame.method, params:frame.params, passive});
      let result;
      switch (frame.method) {
        case 'applications.list': result = {applications:[app], sessions:[{id:thread,title:'修复菜单',applicationId:app.id,cwd:options.cwd || app.path,preview:'已有内容',state:'completed',lastSentAt:100}],nextCursor:null}; break;
        case 'worktrees.list': result = {worktrees:app.worktrees || [], branches:['master','feature']}; break;
        case 'models.list': result = {models:[]}; break;
        case 'sidechat.list': result = {sessions:options.sideSessions || [],nextCursor:null}; break;
        case 'history.read': result = {entries:history,artifacts,nextCursor:options.historyCursor || null,contextUsage:options.contextUsage}; break;
        case 'operation.read': result = {cursor:frame.params.cursor,events:[],operation:{id:frame.params.operationId,threadId:thread,state:'running'},approvals:[],artifacts:[],followups:[]}; break;
        case 'commands.list': result = {tasks:[]}; break;
        case 'commands.start': result = {id:frame.params.requestId,name:frame.params.name,state:'running'}; break;
        case 'commands.read': result = {cursor:12,output:'tests passed',hasMore:false,task:{id:frame.params.taskId,name:'运行测试',command:'go test ./...',state:'completed',exitCode:0}}; break;
        case 'turn.start':
          requests++;
          if (failSend && requests === 1) throw new Error('connection closed');
          result = {id:'operation-1',threadId:thread,state:'starting'}; break;
        default: result = {};
      }
      return {kind:'result',result};
    }
  });
  if (options.notificationPermission) context.window.Notification = class {
    static permission = options.notificationPermission;
    static async requestPermission() { this.permission = options.grantNotifications ? 'granted' : 'denied'; return this.permission; }
    constructor(title, options) { this.title = title; this.options = options; notifications.push(this); }
    close() { this.closed = true; }
  };
  context.window.hakoWorkshopConnection = {
    async pair() {}, async browserID() { return '12345678'; },
    connect:async () => [{id:pc,name:'Windows',online:true}], close() {}, select() {}, load:() => null,
    list:() => [{id:pc,name:'Windows',address:'https://workshop.example.test/'}],
    upload:async (computer, file) => { uploads.push(file); return file.id; },
    call:async (computer, method, params, userInitiated) => {
      const reply = await context.api('direct', 'POST', {method, params}, !userInitiated);
      if (reply.kind === 'failure') throw new Error(reply.error.message, {cause:reply.error.code});
      return reply.result;
    },
    watch:(computer, operation, cursor) => new context.EventSource(`/direct/${operation}/${cursor}`),
    watchNotifications:computer => new context.EventSource(`/notifications/${computer}`),
    async artifact(computer, threadId, artifactId) {
      const parts = []; let offset = 0;
      do {
        const reply = await context.api('direct', 'POST', {method:'artifact.read',params:{threadId,artifactId,offset}});
        parts.push(Buffer.from(reply.result.content, 'base64')); offset = reply.result.nextOffset;
        if (offset === reply.result.total) break;
      } while (true);
      return new Blob(parts);
    }
  };
  for (const script of ['marked.js', 'workshop-markdown.js', 'workshop-prototype.js', 'workshop.js']) {
    vm.runInContext(readFileSync(new URL('../internal/server/web/' + script, `file://${__filename}`), 'utf8'), context);
  }
  vm.runInContext(readFileSync(new URL('../internal/server/web/workshop-commands.js', `file://${__filename}`), 'utf8'), context);
  // Transcript fixtures explicitly open historical sessions from the all-sessions tab.
  el('workshop-tab-all').events.click();
  await context.window.hakoWorkshop.start();
  await tick();
  const group = el('workshop-projects').children[0];
  const sessionButton = group.children.find(child => child.className === 'workshop-session');
  await sessionButton.events.click();
  function page(cursor, events, state = 'running') {
    return {cursor,events,operation:{id:'operation-1',threadId:thread,state},approvals:[],artifacts:[],followups:[]};
  }
  return {el,calls,sources,timers,intervals,context,group,page,revoked,uploads,media,opened,notifications,documentEvents, failNextSend() { failSend = true; },
    revealImages() { for (const observer of observers) observer.callback([...observer.targets].map(target => ({target,isIntersecting:true}))); },
    async send(text) { el('workshop-message').value = text; el('workshop-message').events.input(); await el('workshop-compose').events.submit({preventDefault() {}}); await tick(); },
    async retry() { await el('workshop-retry').events.click(); await tick(); }};
}
function tick() { return new Promise(resolve => setImmediate(resolve)); }
test('streaming keeps history and command nodes mounted, and follows only at the bottom', async () => {
  const history = Array.from({length:300}, (_,i) => ({id:'past-'+i,kind:'item',role:'assistant',text:'已有内容 '+i}));
  history.push({id:'tool',kind:'commandExecution',text:'检查\n详细信息'});
  const w = await workshop(history);
  await w.send('继续');
  const target = w.el('workshop-transcript'), source = w.sources.at(-1);
  const rows = target.children.slice();
  target.scrollHeight = 5000; target.clientHeight = 600; target.scrollTop = 4350;
  const emit = cursor => source.emit(w.page(cursor,[{kind:'delta',id:'reply',role:'assistant',text:'字'}]));
  emit(10);
  const first = target.children.at(-1);
  emit(20);
  assert.equal(target.scrollTop,4350);
  assert.equal(target.children.length,rows.length+1);
  rows.forEach((row,i) => assert.equal(target.children[i],row));
  assert.notEqual(target.children.at(-1),first);
  assert.match(text(target.children.at(-1)),/字字/);
  target.scrollTop = 4400; emit(30);
  assert.equal(target.scrollTop,5000);
  w.context.window.hakoWorkshop.reset();
});
const worktreeFixtures = [
  {id:'main-tree',path:'C:\\Code\\hako',branch:'master',isMain:true,locked:false,missing:false,changes:2},
  {id:'feature-tree',path:'C:\\Code\\trees\\feature',branch:'feature',isMain:false,locked:false,missing:false,changes:0},
  {id:'missing-tree',path:'C:\\Code\\trees\\missing',branch:'missing',isMain:false,locked:false,missing:true}
];
async function worktreePicker(w) {
  w.el('workshop-worktree-open').events.click(); await tick();
  return w.el('workshop-worktree-list').children;
}
test('worktree header uses the session directory and switching preserves the original session and per-worktree drafts', async () => {
  const w = await workshop(undefined, [], new Map(), {application:{worktrees:worktreeFixtures},cwd:'C:\\Code\\trees\\feature\\src'});
  assert.match(w.el('workshop-worktree-open').textContent, /feature/);
  assert.match(w.el('workshop-worktree-open').title, /trees\\feature/);
  w.el('workshop-message').value = '原会话草稿'; w.el('workshop-message').events.input();
  let rows = await worktreePicker(w);
  assert.equal(rows[1].children[1].disabled, true, 'The matching parent worktree is current');
  assert.equal(rows[2].children[1].disabled, true, 'Missing worktrees cannot be selected');
  await rows[0].children[1].events.click();
  assert.equal(w.el('workshop-title').textContent, '新会话');
  assert.match(w.el('workshop-worktree-open').textContent, /master/);
  w.el('workshop-message').value = '主工作区草稿'; w.el('workshop-message').events.input();
  rows = await worktreePicker(w); await rows[1].children[1].events.click();
  w.el('workshop-message').value = '分支草稿'; w.el('workshop-message').events.input();
  rows = await worktreePicker(w); await rows[0].children[1].events.click();
  assert.equal(w.el('workshop-message').value, '主工作区草稿');
  await descendants(w.el('workshop-projects'), 'workshop-session')[0].events.click();
  assert.equal(w.el('workshop-message').value, '原会话草稿');
  assert.match(w.el('workshop-worktree-open').textContent, /feature/);
  await w.send('继续原会话');
  const request = w.calls.find(item => item.method === 'turn.start');
  assert.equal(request.params.threadId, 'thread-1');
  assert.equal('worktreeId' in request.params, false, 'An existing thread is never rebound');
});
test('new-session retries retain the chosen worktree and the original request ID', async () => {
  const w = await workshop(undefined, [], new Map(), {application:{worktrees:worktreeFixtures}});
  const rows = await worktreePicker(w); await rows[1].children[1].events.click();
  w.failNextSend(); await w.send('分支任务');
  const first = w.calls.find(item => item.method === 'turn.start');
  assert.equal(first.params.worktreeId, 'feature-tree');
  assert.equal('threadId' in first.params, false);
  await w.retry();
  const requests = w.calls.filter(item => item.method === 'turn.start');
  assert.equal(requests[1].params.requestId, first.params.requestId);
  assert.equal(requests[1].params.worktreeId, 'feature-tree');
});
test('creating a worktree retries explicitly with the same parameters and switches only after confirmation', async () => {
  const w = await workshop(undefined, [], new Map(), {application:{worktrees:worktreeFixtures}});
  const previous = w.context.api, creates = [];
  w.context.api = async (...args) => {
    if (args[2]?.method !== 'worktrees.create') return previous(...args);
    creates.push(args[2].params);
    if (creates.length === 1) throw new Error('connection lost');
    return {kind:'result',result:{id:'created-tree',path:'C:\\Code\\trees\\new',branch:'new-branch',isMain:false,missing:false}};
  };
  await worktreePicker(w);
  assert.equal(w.el('workshop-worktree-base').value, 'master');
  w.el('workshop-worktree-branch').value = 'new-branch';
  await w.el('workshop-worktree-form').events.submit({preventDefault() {}});
  assert.equal(creates.length, 1);
  assert.equal(w.el('workshop-title').textContent, '修复菜单');
  assert.equal(w.el('workshop-worktree-branch').disabled, true);
  assert.equal(w.el('workshop-worktree-create').textContent, '重试创建');
  await w.el('workshop-worktree-form').events.submit({preventDefault() {}});
  assert.deepEqual(creates[1], creates[0]);
  assert.equal(w.el('workshop-worktree-dialog').open, false);
  assert.match(w.el('workshop-worktree-open').textContent, /new-branch/);
  await w.send('新工作区任务');
  assert.equal(w.calls.find(item => item.method === 'turn.start').params.worktreeId, 'created-tree');
});
test('a delayed worktree creation cannot replace another selected session', async () => {
  const w = await workshop(undefined, [], new Map(), {application:{worktrees:worktreeFixtures}});
  const previous = w.context.api; let finish;
  w.context.api = async (...args) => args[2]?.method === 'worktrees.create' ? new Promise(resolve => {finish = resolve;}) : previous(...args);
  await worktreePicker(w); w.el('workshop-worktree-branch').value = 'new-branch';
  const pending = w.el('workshop-worktree-form').events.submit({preventDefault() {}}); await tick();
  w.el('workshop-worktree-close').events.click();
  await descendants(w.el('workshop-projects'), 'workshop-session')[0].events.click();
  finish({kind:'result',result:{id:'created-tree',path:'C:\\Code\\trees\\new',branch:'new-branch'}}); await pending;
  assert.equal(w.el('workshop-title').textContent, '修复菜单');
  assert.match(w.el('workshop-worktree-open').textContent, /master/);
});
function text(element) { return [element.textContent || '', ...element.children.map(text)].join(' '); }
function descendants(element, className) {
  return [...(element.className === className ? [element] : []), ...element.children.flatMap(child => descendants(child, className))];
}
async function until(predicate) {
  for (let i = 0; i < 200; i++) {
    if (predicate()) return;
    await new Promise(resolve => setTimeout(resolve, 5));
  }
  assert.fail('Image loading did not settle');
}
function imageReply(params, data = Buffer.from('message image')) {
  const bytes = data.subarray(params.offset, params.offset + 24 * 1024);
  return {kind:'result',result:{offset:params.offset,total:data.length,nextOffset:params.offset + bytes.length,
    revision:createHash('sha256').update(data).digest('hex'),content:bytes.toString('base64')}};
}

const executionPlan = (turnId, plan = [{step:'检查代码',status:'completed'}, {step:'验证结果',status:'inProgress'}, {step:'交付',status:'pending'}]) =>
  ({id:'plan-' + turnId,kind:'plan',turnId,text:'按计划推进',plan});
function emitPlanPage(w, cursor, turnId, events, state = 'running') {
  const page = w.page(cursor, events, state); page.operation.turnId = turnId; w.sources.at(-1).emit(page);
}

test('assistant messages render markdown while user messages preserve literal text', async () => {
  const w = await workshop([
    {id:'user',kind:'item',role:'user',text:'**原文**'},
    {id:'reply',kind:'item',role:'assistant',text:'**加粗**，`fetch`\n\n- 列表项'}
  ]);
  const rows = w.el('workshop-transcript').children.filter(child => child.tag === 'article');
  assert.equal(rows[0].children.find(child => child.className === 'workshop-message-text').textContent, '**原文**');
  const markdown = rows[1].children.find(child => child.className === 'workshop-markdown');
  assert.ok(markdown);
  assert.equal(markdown.children[0].children[0].tag, 'strong');
  assert.match(text(markdown), /加粗.*fetch.*列表项/s);
});

test('streamed markdown replaces partial syntax and reuses unchanged rendered history', async () => {
  const w = await workshop([{id:'old',kind:'item',role:'assistant',text:'**已有回复**'}]);
  const old = descendants(w.el('workshop-transcript'), 'workshop-markdown')[0];
  await w.send('继续');
  w.sources.at(-1).emit(w.page(1,[{id:'stream',kind:'delta',role:'assistant',text:'**正在'}]));
  assert.ok(text(w.el('workshop-transcript')).includes('**正在'));
  w.sources.at(-1).emit(w.page(2,[{id:'stream',kind:'delta',role:'assistant',text:'完成**\n\n```js\nconst value = 1;'}]));
  const [retained, latest] = descendants(w.el('workshop-transcript'), 'workshop-markdown');
  assert.equal(retained, old, 'Unchanged history reuses the rendered node');
  assert.equal(latest.children[0].children[0].tag, 'strong');
  assert.equal(latest.children[1].tag, 'pre');
  assert.ok(text(latest).includes('const value = 1;'));
  assert.ok(!text(latest).includes('**正在完成**'));
});

test('completed history displays one completion footer per round on its final text reply', async () => {
  const completedAt = Math.floor(Date.now() / 1000), firstTurn = {id:'first',state:'completed',startedAt:completedAt-222,completedAt,durationMs:222900};
  const secondTurn = {id:'second',state:'completed',startedAt:completedAt-3,completedAt,durationMs:3100};
  const history = [
    {id:'analysis',kind:'item',role:'assistant',turnId:'first',text:'检查中',turn:firstTurn},
    {id:'first-final',kind:'item',role:'assistant',turnId:'first',text:'第一轮完成',turn:firstTurn},
    {id:'second-final',kind:'item',role:'assistant',turnId:'second',text:'第二轮完成',turn:secondTurn},
    {id:'image',kind:'imageGeneration',role:'assistant',turnId:'second',text:'图片生成',turn:secondTurn},
    {id:'empty',kind:'item',role:'assistant',turnId:'second',text:'  ',turn:secondTurn}
  ];
  for (let i = 0; i < 2; i++) {
    const w = await workshop(history), rows = w.el('workshop-transcript').children.filter(child => child.tag === 'article');
    const footers = descendants(w.el('workshop-transcript'), 'workshop-message-metadata');
    assert.equal(footers.length, 2);
    assert.equal(descendants(rows[0], 'workshop-message-metadata').length, 0);
    assert.match(text(rows[1]), /耗时 3 分 42 秒/);
    assert.match(text(rows[2]), /耗时 3 秒/);
    assert.equal(descendants(rows[3], 'workshop-message-metadata').length, 0);
    const timestamp = footers[0].children.find(child => child.tag === 'time');
    assert.match(timestamp.textContent, /^\d{2}:\d{2}:\d{2}$/);
    assert.equal(timestamp.attributes.datetime, new Date(completedAt * 1000).toISOString());
    assert.match(timestamp.attributes['aria-label'], /^完成于 \d{4}-\d{2}-\d{2} /);
  }
});

test('completion-ordered native history puts earlier tools and progress before the final reply', async () => {
  const turn = {id:'timed-round',state:'completed',completedAt:1700000060,durationMs:60000};
  const timed = (id, start, role = 'assistant', kind = 'item') => ({id,text:id,turnId:turn.id,turn,startedAtMs:start,completedAtMs:9000,role,kind});
  const prompt = timed('开始任务',1000,'user'), progress = timed('正在验证',2000), command = timed('运行测试',3000,'','commandExecution');
  const file = timed('修改文件',3500,'','fileChange'), final = timed('最终回复',4000);
  const w = await workshop([prompt, final, progress, command, file]);
  const transcript = w.el('workshop-transcript'), rows = transcript.children.filter(child => child.tag === 'article');
  assert.deepEqual(rows.flatMap(row => {
    if (row.className === 'workshop-message workshop-command-group') return row.children[1].children.map(record => text(record.children[0].children[0]));
    const body = row.children.find(child => ['workshop-message-text','workshop-markdown'].includes(child.className));
    return [body ? text(body).trim() : row.children[1]?.children[0]?.textContent];
  }),
    ['开始任务','正在验证','运行测试','修改文件','最终回复']);
  assert.match(text(rows[2]), /运行测试/);
  assert.equal(descendants(transcript,'workshop-message-metadata').length,1);
  assert.match(text(rows.at(-1)), /最终回复.*耗时 1 分 0 秒/);
  assert.equal(descendants(rows[1],'workshop-message-metadata').length,0);
});

test('loading an older page restores item start order across the complete loaded turn', async () => {
  const turn = {id:'paged-round',state:'completed',completedAt:1700000060};
  const final = {id:'final',text:'最终结果',role:'assistant',kind:'item',turnId:turn.id,turn,startedAtMs:4000};
  const lateCommand = {id:'command',text:'较早开始的测试',kind:'commandExecution',turnId:turn.id,turn,startedAtMs:2000,completedAtMs:8000};
  const w = await workshop([lateCommand],[],new Map(),{historyCursor:'older'}), previous = w.context.api;
  w.context.api = async (...args) => args[2]?.method === 'history.read' ? {kind:'result',result:{entries:[final],artifacts:[],nextCursor:null}} : previous(...args);
  w.el('workshop-history-more').events.click(); await tick();
  const rows = w.el('workshop-transcript').children.filter(child => child.tag === 'article');
  assert.match(text(rows[0]),/较早开始的测试/);
  assert.match(text(rows[1]),/最终结果/);
  assert.equal(descendants(rows[1],'workshop-message-metadata').length,1);
});

test('history refresh anchors newly discovered records before a later turn without guessing timestamps', async () => {
  const anchor = {id:'anchor',text:'前一轮过程',kind:'item',role:'assistant',turnId:'first'};
  const next = {id:'next',text:'下一轮消息',kind:'item',role:'user',turnId:'next'};
  const w = await workshop([anchor,next]), previous = w.context.api;
  w.context.api = async (...args) => args[2]?.method === 'history.read' ? {kind:'result',result:{entries:[anchor,{id:'tool',kind:'commandExecution',text:'前一轮测试',turnId:'first'}],artifacts:[],nextCursor:null}} : previous(...args);
  await descendants(w.el('workshop-projects'),'workshop-session')[0].events.click();
  const rows = w.el('workshop-transcript').children.filter(child => child.tag === 'article');
  assert.match(text(rows[0]),/前一轮过程/); assert.match(text(rows[1]),/前一轮测试/); assert.match(text(rows[2]),/下一轮消息/);
});

test('live deltas and changed completion timestamps preserve the first start and the final reply footer', async () => {
  const w = await workshop(); await w.send('开始');
  const turn = {id:'live-round',state:'completed',completedAt:1700000060,durationMs:60000};
  const progress = {id:'progress',kind:'item',role:'assistant',turnId:turn.id,text:'检查',startedAtMs:1000};
  const command = {id:'command',kind:'commandExecution',turnId:turn.id,text:'测试',startedAtMs:2000};
  const final = {id:'final',kind:'item',role:'assistant',turnId:turn.id,text:'最终回复',startedAtMs:3000};
  emitPlanPage(w,1,turn.id,[progress,command,final]);
  emitPlanPage(w,2,turn.id,[{id:'progress',kind:'delta',role:'assistant',turnId:turn.id,text:'继续'}]);
  emitPlanPage(w,3,turn.id,[{...progress,text:'检查继续',startedAtMs:5000,completedAtMs:5000},
    {...command,startedAtMs:6000,completedAtMs:6000},{id:'turn-live',kind:'turn',turnId:turn.id,turn}]);
  const rows = w.el('workshop-transcript').children.filter(child => child.tag === 'article');
  assert.match(text(rows.at(-3)),/检查继续/); assert.match(text(rows.at(-2)),/测试/); assert.match(text(rows.at(-1)),/最终回复.*耗时 1 分 0 秒/);
  assert.equal(descendants(w.el('workshop-transcript'),'workshop-message-metadata').length,1);
});

test('a process comment followed by execution records cannot claim to be the completed final reply', async () => {
  const turn = {id:'partial-round',state:'completed',completedAt:1700000060};
  const w = await workshop([{id:'progress',text:'接下来验证',kind:'item',role:'assistant',turnId:turn.id,turn},
    {id:'command',text:'验证命令',kind:'commandExecution',turnId:turn.id,turn}]);
  assert.equal(descendants(w.el('workshop-transcript'),'workshop-message-metadata').length,0);
  assert.match(text(w.el('workshop-transcript')),/接下来验证.*验证命令/);
});

test('timeline ordering keeps structural rows, other turns and equal start times in their original slots', async () => {
  const item = (id, startedAtMs, kind = 'item', turnId = 'round') => ({id,text:id,role:'assistant',kind,turnId,startedAtMs});
  const source = [item('较晚',30), item('通知',1,'notice'), item('无时间',undefined), item('同刻一',20), item('下一轮',1,'item','next'),
    item('排队',1,'followup'), item('较早',10), item('同刻二',20), item('无轮次',1,'item',null)];
  const w = await workshop(source);
  const rows = w.el('workshop-transcript').children.filter(child => child.tag === 'article');
  assert.deepEqual(rows.map(row => {
    const body = row.children.find(child => ['workshop-message-text','workshop-markdown'].includes(child.className));
    return body ? text(body).trim() : undefined;
  }),
    ['较早','通知','无时间','同刻一','下一轮','排队','同刻二','较晚','无轮次']);
  await descendants(w.el('workshop-projects'),'workshop-session')[0].events.click();
  assert.deepEqual(w.el('workshop-transcript').children.filter(child => child.tag === 'article').map(text),rows.map(text), 'Repeated history reconciliation is stable');
});

test('completion timestamps include dates for older days and durations use the round fields', async () => {
  const completedAt = 1700000000;
  const cases = [
    [{durationMs:0}, '耗时 0 秒'],
    [{durationMs:999}, '耗时 0 秒'],
    [{durationMs:3661000}, '耗时 1 小时 1 分 1 秒'],
    [{startedAt:completedAt-82}, '耗时 1 分 22 秒']
  ];
  for (const [fields, expected] of cases) {
    const turn = {id:'round',state:'completed',completedAt,...fields};
    const w = await workshop([{id:'reply',kind:'item',role:'assistant',text:'完成',turnId:'round',turn}]);
    const [footer] = descendants(w.el('workshop-transcript'), 'workshop-message-metadata');
    assert.match(footer.children.find(child => child.tag === 'time').textContent, /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/);
    assert.ok(text(footer).includes(expected));
  }
});

test('native completion adds the footer before operation polling catches up and survives stale snapshots', async () => {
  const w = await workshop(); await w.send('开始');
  const turn = {id:'round',state:'completed',startedAt:1700000000,completedAt:1700000060,durationMs:60500};
  const reply = {id:'final',kind:'item',role:'assistant',text:'已完成',turnId:'round'};
  emitPlanPage(w, 1, 'round', [{...reply,turn}]);
  assert.equal(descendants(w.el('workshop-transcript'), 'workshop-message-metadata').length, 0, 'A cached completed snapshot cannot finish a live round');
  emitPlanPage(w, 2, 'round', [{id:'turn-round',kind:'turn',turnId:'round',turn}]);
  assert.equal(descendants(w.el('workshop-transcript'), 'workshop-message-metadata').length, 1);
  assert.match(text(w.el('workshop-transcript')), /耗时 1 分 0 秒/);
  assert.equal(w.el('workshop-transcript').children.filter(child => child.tag === 'article').length, 3, 'The accepted user message is retained; native turn control records have no empty row');
  emitPlanPage(w, 3, 'round', [{...reply,turn:{...turn,state:'inProgress',completedAt:null,durationMs:null}}], 'completed');
  await tick();
  assert.match(text(w.el('workshop-transcript')), /耗时 1 分 0 秒/);
  emitPlanPage(w, 4, 'next', [{id:'next',kind:'item',role:'assistant',turnId:'next',text:'下一轮开始'}]);
  assert.equal(descendants(w.el('workshop-transcript'), 'workshop-message-metadata').length, 1, 'Starting another round retains the earlier round footer');
});

test('missing and invalid timing never fabricate a completion time or duration', async () => {
  const cases = [
    {state:'inProgress',completedAt:1700000000,durationMs:1000},
    {state:'failed',completedAt:1700000000,durationMs:1000},
    {state:'completed'},
    {state:'completed',startedAt:1700000000,completedAt:-1,durationMs:-1},
    {state:'completed',completedAt:253402300800,durationMs:-1}
  ];
  for (const fields of cases) {
    const w = await workshop([{id:'reply',kind:'item',role:'assistant',text:'回复',turnId:'round',turn:{id:'round',...fields}}]);
    assert.equal(descendants(w.el('workshop-transcript'), 'workshop-message-metadata').length, 0);
  }
  const w = await workshop([{id:'reply',kind:'item',role:'assistant',text:'回复',turnId:'round',turn:{id:'round',state:'completed',startedAt:1700000100,completedAt:1700000000}}]);
  const [footer] = descendants(w.el('workshop-transcript'), 'workshop-message-metadata');
  assert.equal(footer.children.length, 1, 'A known timestamp can display alone when the duration is invalid');
  assert.equal(footer.children[0].tag, 'time');
});

test('execution plan restores history but each page starts collapsed without moving the transcript', async () => {
  const storage = new Map(), plan = executionPlan('round');
  const w = await workshop([plan], [], storage);
  assert.equal(w.el('workshop-plan-count').textContent, '1/3');
  assert.equal(w.el('workshop-plan-badge').textContent, '3');
  assert.equal(w.el('workshop-plan-badge').hidden, false);
  assert.equal(w.el('workshop-plan-summary').textContent, '验证结果');
  assert.match(text(w.el('workshop-plan-content')), /已完成.*进行中.*待开始/);
  assert.equal(w.el('workshop-plan-body').hidden, true);
  const transcript = w.el('workshop-transcript'); transcript.scrollTop = 37;
  await w.el('workshop-plan-toggle').events.click();
  assert.equal(w.el('workshop-plan-body').hidden, false);
  assert.equal(w.el('workshop-plan-toggle').attributes['aria-expanded'], 'true');
  assert.equal(w.el('workshop-plan-count').textContent, '1/3');
  assert.equal(transcript.scrollTop, 37);
  const reopened = await workshop([plan], [], storage);
  assert.equal(reopened.el('workshop-plan-body').hidden, true);
  await reopened.el('workshop-plan-toggle').events.click();
  assert.equal(reopened.el('workshop-plan-body').hidden, false);
});

test('plan updates replace steps, preserve independent scroll, and retain actual states on completion', async () => {
  const w = await workshop(); await w.send('开始');
  emitPlanPage(w, 1, 'round', [executionPlan('round')]);
  const content = w.el('workshop-plan-content'), original = content.children[0];
  w.el('workshop-plan-body').scrollTop = 53;
  emitPlanPage(w, 2, 'round', [{id:'reply',kind:'delta',role:'assistant',text:'继续'}]);
  assert.equal(content.children[0], original, 'Unrelated streaming does not rebuild the panel');
  const updated = executionPlan('round', [{step:'检查代码',status:'completed'}, {step:'验证结果',status:'completed'}, {step:'交付',status:'pending'}]);
  emitPlanPage(w, 3, 'round', [updated]);
  assert.equal(w.el('workshop-plan-count').textContent, '2/3');
  assert.equal(w.el('workshop-plan-body').scrollTop, 53);
  assert.equal(descendants(content, 'workshop-plan-step').length, 3);
  emitPlanPage(w, 4, 'round', [], 'failed');
  assert.equal(w.el('workshop-plan-count').textContent, '2/3', 'Failure must not mark unfinished steps as completed');
  emitPlanPage(w, 5, 'round', [], 'completed');
  assert.equal(w.el('workshop-plan-count').textContent, '2/3');
  await tick();
});

test('new turns cannot reuse older plans and empty plans clear both panel and historical card', async () => {
  const w = await workshop([executionPlan('old')]); await w.send('新任务');
  assert.equal(w.el('workshop-plan-count').textContent, '', 'A starting operation has no current plan');
  assert.equal(w.el('workshop-plan-badge').hidden,true);
  emitPlanPage(w, 1, 'next', []);
  assert.match(text(w.el('workshop-plan-content')), /当前轮次暂无执行计划/);
  emitPlanPage(w, 2, 'next', [executionPlan('next')]);
  assert.equal(w.el('workshop-plan-count').textContent, '1/3');
  emitPlanPage(w, 3, 'next', [executionPlan('next', [])]);
  assert.equal(w.el('workshop-plan-count').textContent, '');
  assert.equal(w.el('workshop-plan-badge').hidden,true);
  assert.equal(descendants(w.el('workshop-transcript'), 'workshop-plan-details').length, 1, 'Only the previous turn remains in history');
});

test('current operation wins over cached completed message snapshots after steer and reconnect', async () => {
  const w = await workshop(); await w.send('开始');
  emitPlanPage(w, 1, 'round', [executionPlan('round')]);
  emitPlanPage(w, 2, 'round', [{id:'steer',kind:'item',role:'user',text:'继续',turnId:'round',turn:{id:'round',state:'completed'}}]);
  assert.equal(w.el('workshop-plan-summary').textContent, '验证结果');
  w.sources.at(-1).onerror();
  assert.equal(w.el('workshop-plan-count').textContent, '1/3', 'Disconnection retains the last known plan');
  w.context.window.hakoWorkshopConnection.call = async (pc, method, params) => method === 'operation.read'
    ? {...w.page(3, [executionPlan('round', [{step:'最终检查',status:'inProgress'}])]), operation:{id:'operation-1',threadId:'thread-1',state:'running',turnId:'round'}}
    : (await w.context.api('direct', 'POST', {method,params})).result;
  await w.timers.at(-1)();
  assert.equal(w.el('workshop-plan-summary').textContent, '最终检查');
});

test('switching sessions and resetting never expose the previous execution plan', async () => {
  const w = await workshop([executionPlan('round')]);
  assert.equal(w.el('workshop-plan-count').textContent, '1/3');
  await w.group.children[0].children.find(child => child.className === 'workshop-project-new').events.click({preventDefault() {},stopPropagation() {}});
  assert.equal(w.el('workshop-plan-count').textContent, '');
  assert.match(text(w.el('workshop-plan-content')), /当前轮次暂无执行计划/);
  w.context.window.hakoWorkshop.reset();
  assert.match(text(w.el('workshop-plan-content')), /选择会话/);
});

test('narrow layouts use a dismissible drawer independently of the desktop panel state', async () => {
  const storage = new Map(), w = await workshop([executionPlan('round')], [], storage, {narrow:true});
  assert.equal(w.el('workshop-plan-body').hidden, true);
  await w.el('workshop-plan-toggle').events.click();
  assert.equal(w.el('workshop-plan-body').hidden, false);
  assert.equal(w.el('workshop-plan-backdrop').hidden, false);
  w.el('workshop-plan-panel').events.keydown({key:'Escape',preventDefault() {}});
  assert.equal(w.el('workshop-plan-body').hidden, true);
  assert.equal(w.el('workshop-plan-toggle').focused, true);
  await w.el('workshop-plan-toggle').events.click();
  w.el('workshop-plan-backdrop').events.click();
  assert.equal(w.el('workshop-plan-backdrop').hidden, true);
  w.media.matches = false; w.media.change();
  assert.equal(w.el('workshop-plan-body').hidden, true, 'Desktop retains its initially collapsed state');
  assert.equal(storage.has('hako.workshop.plan-panel.v1'), false);
});

test('prototype cards belong to their delivered messages and match complete paths instead of filenames', async () => {
  const first = {id:'a'.repeat(24),name:'build-progress',path:'C:\\Code\\hako\\work\\build.html',threadId:'thread-1'};
  const second = {id:'b'.repeat(24),name:'build-progress-second',path:'C:\\Code\\hako\\other\\build.html',threadId:'thread-1'};
  const changed = {id:'c'.repeat(24),name:'file-change',path:'C:\\Code\\hako\\work\\file-change.html',threadId:'thread-1'};
  const other = {id:'d'.repeat(24),name:'archive',path:'C:\\Code\\hako\\work\\archive.html',threadId:'thread-1'};
  const ref = (path, title) => 'visualize' + JSON.stringify({path,title}) + '';
  const w = await workshop([
    {id:'tool',kind:'fileChange',text:first.path},
    {id:'user',kind:'item',role:'user',text:second.path},
    {id:'first',kind:'item',role:'assistant',text:'第一版\n' + ref(first.path,'构建进度')},
    {id:'second',kind:'item',role:'assistant',text:'第二版\n' + ref(second.path,'另一份构建原型')},
    {id:'changed',kind:'fileChange',text:'更新 work/file-change.html'},
    {id:'basename',kind:'item',role:'assistant',text:'build.html'}
  ],[first,second,changed,other]);
  const rows = w.el('workshop-transcript').children.filter(child => child.tag === 'article'), cards = row => descendants(row,'workshop-artifact-card');
  assert.equal(cards(rows[0]).length,0,'The delivered reply takes precedence over a file change');
  assert.equal(cards(rows[1]).length,0,'User messages do not receive prototype cards');
  assert.match(text(cards(rows[2])[0]),/构建进度.*原型 · 点击预览/);
  assert.match(text(cards(rows[3])[0]),/另一份构建原型/);
  assert.equal(cards(rows[4]).length,0,'HTML source changes are not prototype deliveries');
  assert.equal(cards(rows[5]).length,0,'A shared basename cannot take a different prototype');
  assert.equal(rows.length,6,'Unplaced files must not create a trailing prototype gallery');
  assert.equal(descendants(w.el('workshop-transcript'),'workshop-artifact-card').length,2);
  assert.doesNotMatch(text(w.el('workshop-transcript')),/visualize|构建进度"/);
  assert.equal(w.calls.filter(call => call.method === 'artifact.read').length,0,'Cards do not eagerly read every HTML file');
  w.context.window.hakoWorkshop.reset();
});

test('streaming prototype references render one card and hide incomplete control syntax', async () => {
  const artifact = {id:'a'.repeat(24),name:'progress',path:'C:/Code/hako/work/progress.html',threadId:'thread-1'};
  const w = await workshop(); await w.send('继续');
  const source = w.sources.at(-1), transcript = w.el('workshop-transcript');
  source.emit(w.page(10,[{kind:'delta',id:'reply',role:'assistant',text:'已完成。\nvisualize{"path":"C:/Code/hako/work/progress.html",'}]));
  assert.match(text(transcript),/已完成/);
  assert.doesNotMatch(text(transcript),/visualize|progress.html/);
  const complete = w.page(20,[{kind:'delta',id:'reply',role:'assistant',text:'"title":"构建进度"}'}]); complete.artifacts = [artifact];
  source.emit(complete);
  assert.equal(descendants(transcript,'workshop-artifact-card').length,1);
  const next = w.page(30,[{kind:'delta',id:'reply',role:'assistant',text:'\n可打开预览。'}]); next.artifacts = [artifact]; source.emit(next);
  assert.equal(descendants(transcript,'workshop-artifact-card').length,1);
  assert.match(text(transcript),/可打开预览/);
  assert.doesNotMatch(text(transcript),/visualize|"title"/);
  w.context.window.hakoWorkshop.reset();
});

test('completion history refresh keeps delivered cards in place without appending unmatched prototypes', async () => {
  const first = {id:'a'.repeat(24),name:'first',path:'C:/Code/hako/work/first.html',threadId:'thread-1'};
  const second = {id:'b'.repeat(24),name:'second',path:'C:/Code/hako/work/second.html',threadId:'thread-1'};
  const unplaced = {id:'c'.repeat(24),name:'draft',path:'C:/Code/hako/work/draft.html',threadId:'thread-1'};
  const delivered = {id:'reply',kind:'item',role:'assistant',text:'交付 ' + prototypeRef(second.path)};
  const w = await workshop([{id:'old',kind:'item',role:'assistant',text:prototypeRef(first.path)}],[first]);
  await w.send('继续');
  const source = w.sources.at(-1), transcript = w.el('workshop-transcript');
  const cards = () => descendants(transcript,'workshop-artifact-card');
  const live = w.page(1,[delivered]); live.artifacts = [second]; source.emit(live);
  assert.equal(cards().length,2,'Page-scoped metadata must retain the historical card');
  source.emit(w.page(2,[]));
  assert.equal(cards().length,2,'An event page without artifacts must not remove delivered cards');
  const previous = w.context.api;
  w.context.api = async (...args) => args[2]?.method === 'history.read'
    ? {kind:'result',result:{entries:[delivered],artifacts:[second,second,unplaced],nextCursor:null}}
    : previous(...args);
  source.emit(w.page(3,[],'completed'));
  await tick(); await tick();
  assert.equal(cards().length,2,'Completion refresh must neither duplicate cards nor add unmatched files');
  assert.equal(descendants(transcript,'workshop-message workshop-prototype-files').length,0);
  assert.doesNotMatch(text(transcript),/会话原型|draft/);
  const reply = transcript.children.find(row => row.children?.some(child => child.className === 'workshop-artifact-cards' && text(child).includes('second')));
  assert.match(text(reply),/交付.*second/);
  w.context.window.hakoWorkshop.reset();
});

test('loading older history merges artifact metadata without moving or removing newer cards', async () => {
  const latest = {id:'a'.repeat(24),name:'latest',path:'C:/Code/hako/work/latest.html',threadId:'thread-1'};
  const older = {id:'b'.repeat(24),name:'older',path:'C:/Code/hako/work/older.html',threadId:'thread-1'};
  const w = await workshop([{id:'new',kind:'item',role:'assistant',text:prototypeRef(latest.path)}],[latest],new Map(),{historyCursor:'older'});
  const previous = w.context.api;
  w.context.api = async (...args) => args[2]?.method === 'history.read'
    ? {kind:'result',result:{entries:[{id:'old',kind:'item',role:'assistant',text:prototypeRef(older.path)}],artifacts:[older],nextCursor:null}}
    : previous(...args);
  w.el('workshop-history-more').events.click(); await tick(); await tick();
  const rows = w.el('workshop-transcript').children.filter(child => child.tag === 'article');
  assert.equal(rows.length,2);
  assert.match(text(descendants(rows[0],'workshop-artifact-card')[0]),/older/);
  assert.match(text(descendants(rows[1],'workshop-artifact-card')[0]),/latest/);
  w.context.window.hakoWorkshop.reset();
});

test('mobile prototype cards open the isolated phone panel and keep the plan tab independent', async () => {
  const artifact = {id:'a'.repeat(24),name:'progress',path:'C:/Code/hako/work/progress.html',threadId:'thread-1'};
  const w = await workshop([{id:'reply',kind:'item',role:'assistant',text:'原型：' + prototypeRef(artifact.path)}],[artifact]);
  const api = w.context.api, reads = [], html = Buffer.from('<meta name="hako-prototype-device" content="mobile"><h1>构建进度</h1><script>window.test = true</script>');
  w.context.api = async (...args) => {
    if (args[2]?.method !== 'artifact.read') return api(...args);
    reads.push(args[2].params); return imageReply(args[2].params,html);
  };
  await descendants(w.el('workshop-transcript'),'workshop-artifact-card')[0].events.click();
  assert.equal(reads.length,1);
  assert.equal(reads[0].artifactId,artifact.id);
  assert.equal(reads[0].threadId,'thread-1');
  assert.equal(w.el('workshop-prototype-body').hidden,false);
  assert.equal(w.el('workshop-prototype-name').textContent,'progress');
  assert.equal(w.el('workshop-prototype-toggle').attributes['aria-expanded'],'true');
  assert.equal(w.el('workshop-plan-body').hidden,true);
  const url = w.el('workshop-prototype-frame').src;
  assert.match(url,/^\/consilium\/workshop-prototype-frame.html#/);
  let payload;
  w.el('workshop-prototype-frame').contentWindow = {postMessage:value => { payload = value; }};
  w.el('workshop-prototype-frame').events.load();
  assert.equal(payload.type,'sora-prototype');
  const document = payload.html;
  assert.match(document,/Content-Security-Policy.*default-src 'none'/);
  assert.match(document,/<h1>构建进度<\/h1>/);
  w.el('workshop-plan-toggle').events.click();
  assert.equal(w.el('workshop-prototype-body').hidden,true);
  assert.equal(w.el('workshop-plan-body').hidden,false);
  w.el('workshop-prototype-toggle').events.click();
  assert.equal(w.el('workshop-prototype-frame').src,url);
  assert.equal(reads.length,1,'Switching tabs does not reload the prototype');
  w.context.window.hakoWorkshop.reset();
  assert.equal(w.revoked.length,2,'Both cached blob URLs are released');
  const index = readFileSync(new URL('../internal/server/web/index.html', `file://${__filename}`),'utf8');
  assert.match(index,/<iframe id="workshop-preview-frame"[^>]*sandbox=""/);
  assert.match(index,/<iframe id="workshop-prototype-frame"[^>]*sandbox="allow-scripts"/);
  assert.doesNotMatch(index,/id="workshop-artifacts"/,'The fixed strip above the composer is removed');
});

test('desktop prototype opens a separate tab, keeps a reopen link and permits a manual device correction', async () => {
  const artifact={id:'desktop',name:'Dashboard',path:'C:/Code/hako/desktop.html',threadId:'thread-1'};
  const w=await workshop([{id:'reply',kind:'item',role:'assistant',text:prototypeRef(artifact.path)}],[artifact]);
  w.context.window.hakoWorkshopConnection.artifact=async()=>new Blob(['<meta name="hako-prototype-device" content="desktop"><h1>Dashboard</h1>']);
  const card=descendants(w.el('workshop-transcript'),'workshop-artifact-card')[0];
  await card.events.click();
  assert.equal(w.opened.length,1);assert.equal(w.opened[0][1],'_blank');assert.equal(w.opened[0][2],'noopener,noreferrer');
  assert.equal(w.el('workshop-prototype-stage').hidden,true);
  assert.equal(w.el('workshop-prototype-desktop-link').href,w.opened[0][0]);
  const html=await(await fetch(w.opened[0][0])).text();assert.match(html,/sandbox=""/);assert.match(html,/Dashboard/);
  w.el('workshop-prototype-device').value='mobile';w.el('workshop-prototype-device').events.change();
  assert.equal(w.el('workshop-prototype-stage').hidden,false);
  await card.events.click();assert.equal(w.opened.length,1,'The manual mobile choice is retained for this artifact');
  w.context.window.hakoWorkshop.reset();assert.ok(w.revoked.includes(w.opened[0][0]));
});

test('refreshing an automatically classified artifact reads the updated device marker', async () => {
  const artifact={id:'changing',name:'Changing',path:'C:/Code/hako/changing.html',threadId:'thread-1'};
  const w=await workshop([{id:'reply',kind:'item',role:'assistant',text:prototypeRef(artifact.path)}],[artifact]);
  let type='mobile';
  w.context.window.hakoWorkshopConnection.artifact=async()=>new Blob([`<meta name="hako-prototype-device" content="${type}">`]);
  await descendants(w.el('workshop-transcript'),'workshop-artifact-card')[0].events.click();
  type='desktop';w.el('workshop-prototype-refresh').events.click();await tick();await tick();
  assert.equal(w.el('workshop-prototype-device').value,'desktop');assert.equal(w.opened.length,1);
  w.context.window.hakoWorkshop.reset();
});

test('unclassified prototypes ask for a device and cancelling or hiding the workshop prevents late previews', async () => {
  const artifact={id:'unclassified',name:'Example',path:'C:/Code/hako/example.html',threadId:'thread-1'};
  const w=await workshop([{id:'reply',kind:'item',role:'assistant',text:prototypeRef(artifact.path)}],[artifact]);
  w.context.window.hakoWorkshopConnection.artifact=async()=>new Blob(['<h1>Example</h1>']);
  const card=descendants(w.el('workshop-transcript'),'workshop-artifact-card')[0];
  const opening=card.events.click();await tick();assert.equal(w.el('workshop-prototype-type-dialog').open,true);
  w.el('workshop-prototype-type-cancel').events.click();await opening;
  assert.equal(w.opened.length,0);assert.equal(w.el('workshop-prototype-stage').hidden,true);
  const selecting=card.events.click();await tick();w.el('workshop-prototype-type-mobile').events.click();await selecting;
  const url=w.el('workshop-prototype-frame').src;assert.ok(url);
  await card.events.click();assert.equal(w.el('workshop-prototype-frame').src,url,'Reopening a cached artifact preserves the iframe');
  let finish;
  w.context.window.hakoWorkshopConnection.artifact=()=>new Promise(resolve=>{finish=resolve;});
  const late=descendants(w.el('workshop-transcript'),'workshop-artifact-card')[0];
  w.el('workshop-prototype-refresh').events.click();await tick();
  w.context.window.hakoWorkshop.setVisible(false);w.el('workshop-page').hidden=true;
  finish(new Blob(['<meta name="hako-prototype-device" content="desktop">']));await tick();await tick();
  assert.equal(w.opened.length,0);assert.equal(w.el('workshop-prototype-type-dialog').open,false);
  w.context.window.hakoWorkshop.reset();assert.ok(w.revoked.length > 0);
});

test('message images display inline, retain captions and reuse downloads across stream updates and previews', async () => {
  const w = await workshop([
    {id:'photos',kind:'item',role:'user',text:'请查看截图\n[图片 × 3]'},
    {id:'generated',kind:'imageGeneration',role:'assistant',state:'completed',text:'[图片 × 1]'},
    {id:'generating',kind:'imageGeneration',role:'assistant',state:'running',text:'正在生成'},
    {id:'literal',kind:'item',role:'user',text:'正文中的 [图片 × 1] 不代表附件'}
  ]);
  const api = w.context.api, reads = [], data = Buffer.alloc(30 * 1024, 17);
  let activeReads = 0, maximumReads = 0;
  w.context.api = async (...args) => {
    if (args[2]?.method !== 'image.read') return api(...args);
    activeReads++; maximumReads = Math.max(maximumReads, activeReads);
    await tick(); activeReads--;
    reads.push(args[2].params); return imageReply(args[2].params, data);
  };
  const transcript = w.el('workshop-transcript'), tiles = descendants(transcript, 'workshop-message-image');
  assert.equal(tiles.length, 4);
  assert.match(text(transcript), /请查看截图/);
  assert.equal(descendants(transcript.children.filter(child => child.tag === 'article')[0], 'workshop-message-text')[0].textContent, '请查看截图');
  assert.equal(descendants(transcript.children.filter(child => child.tag === 'article')[1], 'workshop-message-text').length, 0);
  assert.match(text(transcript), /正文中的 \[图片 × 1\] 不代表附件/);
  assert.equal(reads.length, 0, 'Images outside the visible transcript are not downloaded');
  w.revealImages();
  await until(() => tiles.every(tile => tile.children[0].src));
  for (const tile of tiles) {
    tile.children[0].events.load();
    assert.equal(tile.children[0].hidden, false);
    assert.equal(tile.children[1].hidden, true);
  }
  assert.equal(reads.length, 8, 'Each image is read in verified chunks');
  assert.equal(maximumReads, 3, 'Automatic image reads leave room for chat and progress requests');
  assert.deepEqual(reads.filter(p => p.offset === 0).map(p => [p.messageId,p.index]), [['photos',0],['photos',1],['photos',2],['generated',0]]);
  await tiles[0].events.click();
  assert.equal(w.el('workshop-preview-dialog').open, true);
  assert.equal(w.el('workshop-preview-frame').src, tiles[0].children[0].src);
  await w.send('继续');
  w.sources.at(-1).emit(w.page(10, [{kind:'delta',id:'answer',role:'assistant',text:'正在处理'}]));
  assert.equal(descendants(transcript, 'workshop-message-image')[0], tiles[0]);
  w.revealImages();
  assert.equal(reads.length, 8, 'Streaming and opening a preview reuse the loaded image');
  const urls = tiles.map(tile => tile.children[0].src);
  w.context.window.hakoWorkshop.reset();
  assert.ok(urls.every(url => w.revoked.includes(url)), 'Logout releases cached image URLs');
});

test('inline image failures offer retry without losing the message', async () => {
  const w = await workshop([{id:'photo',kind:'item',role:'user',text:'附件说明\n[图片 × 1]'}]);
  const api = w.context.api; let attempts = 0;
  w.context.api = async (...args) => {
    if (args[2]?.method !== 'image.read') return api(...args);
    attempts++;
    if (attempts === 1) throw new Error('执行电脑离线');
    return imageReply(args[2].params);
  };
  const tile = descendants(w.el('workshop-transcript'), 'workshop-message-image')[0];
  w.revealImages();
  await until(() => !tile.disabled);
  assert.match(text(tile), /图片加载失败，点击重试/);
  assert.equal(tile.title, '执行电脑离线');
  await tile.events.click();
  tile.children[0].events.load();
  assert.equal(tile.children[0].hidden, false);
  assert.match(text(w.el('workshop-transcript')), /附件说明/);
  tile.children[0].events.error();
  assert.equal(tile.children[0].hidden, true);
  assert.match(text(tile), /点击重试/);
  assert.equal(w.revoked.length, 1, 'Undecodable images release their URL');
  w.context.window.hakoWorkshop.reset();
});

test('logout discards in-flight image reads and invalid digests cannot display', async () => {
  const w = await workshop([{id:'photo',kind:'item',role:'user',text:'[图片 × 1]'}]);
  const api = w.context.api; let resolve;
  w.context.api = async (...args) => args[2]?.method === 'image.read'
    ? new Promise(done => { resolve = () => done(imageReply(args[2].params)); }) : api(...args);
  const tile = descendants(w.el('workshop-transcript'), 'workshop-message-image')[0];
  w.revealImages(); await until(() => resolve); w.context.window.hakoWorkshop.reset(); resolve(); await tick();
  assert.equal(tile.children[0].src, undefined);
  assert.equal(w.el('workshop-preview-dialog').open, false);

  const invalid = await workshop([{id:'photo',kind:'item',role:'user',text:'[图片 × 1]'}]);
  invalid.context.api = async (...args) => {
    if (args[0] === 'agents/PC/modules/open') return {result:{module:'workshop',version:1,path:'/ws/workshop/client'}};
    const reply = imageReply(args[2].params); reply.result.revision = '0'.repeat(64); return reply;
  };
  const invalidTile = descendants(invalid.el('workshop-transcript'), 'workshop-message-image')[0];
  invalid.revealImages(); await until(() => !invalidTile.disabled);
  assert.equal(invalidTile.children[0].src, undefined);
  assert.match(invalidTile.title, /文件摘要不匹配/);
  invalid.context.window.hakoWorkshop.reset();
});

test('workshop groups sessions under projects and preserves drafts when switching', async () => {
  const w = await workshop();
  assert.match(text(w.group), /hako.*＋.*修复菜单/);
  assert.doesNotMatch(text(w.group), /已有内容/);
  assert.match(text(w.el('workshop-transcript')), /已有内容/);
  w.el('workshop-message').value = '尚未发送'; w.el('workshop-message').events.input();
  await w.group.children[0].children.find(child => child.className === 'workshop-project-new').events.click({preventDefault() {}, stopPropagation() {}});
  assert.equal(w.el('workshop-message').value, '');
  await w.group.children.find(child => child.className === 'workshop-session').events.click();
  assert.equal(w.el('workshop-message').value, '尚未发送');
  assert.ok(w.calls.filter(call => call.method.endsWith('.list')).every(call => call.passive));
  assert.equal(w.calls.filter(call => call.method === 'history.read').at(-1).passive, false);
});

test('uncertain workshop sends retain the message in the transcript and retry with the same operation request ID', async () => {
  const w = await workshop();
  w.failNextSend();
  await w.send('请修复菜单');
  assert.equal(w.el('workshop-message').value, '');
  assert.match(text(w.el('workshop-transcript')), /请修复菜单.*重试/);
  assert.equal(w.el('workshop-retry').hidden, false);
  assert.equal(w.el('workshop-send').disabled, true);
  await w.retry();
  const sends = w.calls.filter(call => call.method === 'turn.start');
  assert.equal(sends.length, 2);
  assert.equal(sends[0].params.requestId, sends[1].params.requestId);
  assert.equal(sends[0].params.message, sends[1].params.message);
  assert.equal(w.el('workshop-message').value, '');
  assert.equal(w.el('workshop-retry').hidden, true);
});

test('20 second refresh only contacts the paired computer and stops after logout', async () => {
  const w = await workshop(), api = w.context.api;
  const paths = [];
  w.context.api = (...args) => { paths.push(args[0]); return api(...args); };
  const refresh = async () => {
    for (const timer of w.intervals) if (timer.delay === 20000) timer.callback();
    await tick();
  };
  w.calls.length = 0;
  await refresh();
  assert.ok(paths.includes('direct'));
  assert.ok(!paths.includes('session'));
  assert.ok(w.calls.every(call => call.passive));
  await w.el('workshop-refresh').events.click();
  assert.ok(w.calls.some(call => call.method === 'applications.list' && !call.passive));
  w.context.window.hakoWorkshop.reset();
  paths.length = 0;
  await refresh();
  assert.deepEqual(paths, []);
});

test('Enter immediately clears the composer and renders a message before authentication or delivery completes', async () => {
  const w = await workshop(), api = w.context.api;
  let release;
  w.context.api = async (...args) => args[0] === 'session' ? new Promise(resolve => { release = () => resolve({csrfToken:'token'}); }) : api(...args);
  w.el('workshop-message').value = '立即显示，不等网络';
  w.el('workshop-message').events.keydown({key:'Enter',preventDefault(){}});
  assert.equal(w.el('workshop-message').value,'');
  assert.match(text(w.el('workshop-transcript')),/立即显示，不等网络.*发送中/);
  assert.equal(w.calls.filter(call=>call.method==='turn.start').length,0);
  release();await tick();await tick();
  const request=w.calls.find(call=>call.method==='turn.start');
  assert.equal(descendants(w.el('workshop-transcript'),'workshop-message user').length,1);
  w.sources.at(-1).emit(w.page(1,[{id:request.params.requestId,kind:'item',role:'user',text:request.params.message}]));
  assert.equal(descendants(w.el('workshop-transcript'),'workshop-message user').length,1,'The canonical echo replaces the local row');
  assert.doesNotMatch(text(w.el('workshop-transcript')),/发送中/);
});

test('starting another turn keeps accepted local messages before their native history echo arrives', async () => {
  const w=await workshop();await w.send('第一条本地消息');
  w.sources.at(-1).emit(w.page(1,[],'completed'));
  await w.send('第二条本地消息');
  const rows=descendants(w.el('workshop-transcript'),'workshop-message user');
  assert.equal(rows.length,2);
  assert.match(text(rows[0]),/第一条本地消息/);assert.match(text(rows[1]),/第二条本地消息/);
});

test('definite rejection keeps an inline retry and editing restores the message without creating a second failed row', async () => {
  const w=await workshop(),api=w.context.api;let reject=true;
  w.context.api=async (...args)=>{
    if(args[2]?.method==='turn.start'&&reject) throw new Error('任务忙，请稍后发送',{cause:'codex_busy'});
    return api(...args);
  };
  await w.send('修改前的消息');
  await w.el('workshop-refresh').events.click(); await tick();
  const delivery=descendants(w.el('workshop-transcript'),'workshop-message-delivery')[0];
  assert.match(text(delivery),/发送失败.*重试.*编辑/);
  await delivery.children.find(child=>child.textContent==='编辑').events.click();
  assert.equal(w.el('workshop-message').value,'修改前的消息');
  assert.equal(descendants(w.el('workshop-transcript'),'workshop-message user').length,0);
  reject=false;await w.send('修改后的消息');
  assert.equal(descendants(w.el('workshop-transcript'),'workshop-message user').length,1);
  assert.match(text(w.el('workshop-transcript')),/修改后的消息/);
});

test('read query timeouts retry twice with visible progress and keep existing sessions, while writes never retry automatically', async () => {
  const w=await workshop(),api=w.context.api;let reads=0;
  w.context.api=async (...args)=>{
    if(args[2]?.method==='applications.list'){reads++;throw new Error('原始超时提示',{cause:'query_timeout'});}
    return api(...args);
  };
  w.el('workshop-refresh').events.click();await tick();
  assert.match(w.el('workshop-catalog-status').textContent,/自动重试（1\/2）/);
  await w.timers.at(-1)();await tick();
  assert.match(w.el('workshop-catalog-status').textContent,/自动重试（2\/2）/);
  await w.timers.at(-1)();await tick();
  assert.equal(reads,3);
  assert.match(w.el('workshop-catalog-status').textContent,/同步超时，已保留现有内容/);
  assert.ok(descendants(w.el('workshop-projects'),'workshop-session').length);
  w.failNextSend();await w.send('不能自动重发');
  assert.equal(w.calls.filter(call=>call.method==='turn.start').length,1);
});

test('a successful history sync clears its old timeout warning', async () => {
  const w=await workshop(),api=w.context.api;let timeout=true;
  w.context.document.hidden=true;
  w.context.api=async (...args)=>{
    if(timeout&&args[2]?.method==='history.read')throw new Error('慢查询',{cause:'query_timeout'});
    return api(...args);
  };
  await w.el('workshop-refresh').events.click();await tick();await tick();
  assert.match(w.el('workshop-error').textContent,/同步超时/);
  timeout=false;await w.el('workshop-refresh').events.click();await tick();await tick();
  assert.equal(w.el('workshop-error').hidden,true);
});

test('workshop streaming merges deltas once and resumes at the applied cursor', async () => {
  const w = await workshop(); await w.send('开始');
  const source = w.sources.at(-1);
  source.emit(w.page(10, [{kind:'delta',id:'answer',role:'assistant',text:'你好'}]));
  source.emit(w.page(10, [{kind:'delta',id:'answer',role:'assistant',text:'你好'}]));
  assert.equal((text(w.el('workshop-transcript')).match(/你好/g) || []).length, 1);
  source.emit(w.page(20, [{kind:'delta',id:'answer',role:'assistant',text:'世界'}]));
  assert.match(text(w.el('workshop-transcript')), /你好世界/);
  source.onerror(); await w.timers.at(-1)();
  assert.match(w.sources.at(-1).url, /\/operation-1\/20$/);
  w.context.window.hakoWorkshop.reset();
  assert.equal(w.sources.at(-1).closed, true);
  assert.doesNotMatch(text(w.el('workshop-transcript')), /你好世界|已有内容/);
  // A late event from the old authenticated context cannot restore content.
  source.emit(w.page(30, [{kind:'item',id:'secret',role:'assistant',text:'private'}]));
  assert.doesNotMatch(text(w.el('workshop-transcript')), /private|你好世界|已有内容/);
});

test('switching the workshop computer clears the previous transcript immediately', async () => {
  const w = await workshop();
  w.context.window.hakoWorkshopConnection.list = () => [{id:'other',name:'Other',address:'https://other.example.test/'}];
  w.el('workshop-connection-open').events.click();
  w.el('workshop-connection-list').children[0].children[0].events.click();
  assert.doesNotMatch(text(w.el('workshop-transcript')), /已有内容/);
  assert.equal(w.el('workshop-compose').hidden, true);
  w.context.window.hakoWorkshop.reset();
});

test('connection settings show saved computers and open a separate editor without changing selection', async () => {
  const w = await workshop(), client = w.context.window.hakoWorkshopConnection;
  const first = {id:'PC',name:'Windows',address:'https://workshop.example.test/',appId:'app',token:'private-token'};
  const other = {...first,id:'other',name:'Office',address:'https://office.example.test/'};
  client.list = () => [first, other]; client.load = () => first;
  w.el('workshop-connection-open').events.click();
  assert.equal(w.el('workshop-connection-dialog').open, true);
  assert.ok(!w.el('workshop-connection-editor').open);
  assert.equal(w.el('workshop-connection-list').children.length, 2);
  assert.match(text(w.el('workshop-connection-list')), /Windows|Office/);
  assert.doesNotMatch(text(w.el('workshop-connection-list')), /private-token/);
  w.el('workshop-connection-add').events.click();
  assert.equal(w.el('workshop-connection-editor').open, true);
  assert.equal(w.el('workshop-connection-dialog').open, true);
  assert.equal(w.el('workshop-connection-editor-heading').textContent, '添加连接');
  assert.equal(w.el('workshop-connection-token').value, '');
  assert.equal(w.el('workshop-connection-forget').hidden, true);
  w.el('workshop-connection-editor-close').events.click();
  assert.equal(w.el('workshop-connection-dialog').open, true);
  w.el('workshop-connection-list').children[1].children[1].events.click();
  assert.equal(w.el('workshop-connection-editor-heading').textContent, '编辑连接');
  assert.equal(w.el('workshop-connection-name').value, 'Office');
  assert.equal(w.el('workshop-connection-token').type, 'password');
  assert.equal(w.el('workshop-connection-forget').hidden, false);
  assert.equal(client.load().id, 'PC', 'Opening an editor does not switch the execution computer');
});

test('saving and deleting a connection return to the refreshed connection list', async () => {
  const w = await workshop(), client = w.context.window.hakoWorkshopConnection;
  let profiles = [], active = null;
  client.list = () => profiles; client.load = () => active;
  client.save = value => { active = {...value,id:'added'}; profiles.push(active); return active; };
  client.forget = id => { profiles = profiles.filter(item => item.id !== id); active = profiles[0] || null; };
  w.context.window.hakoDialogs.confirm = async () => true;
  w.el('workshop-connection-open').events.click();
  assert.match(text(w.el('workshop-connection-list')), /还没有连接电脑/);
  w.el('workshop-connection-add').events.click();
  w.el('workshop-connection-name').value = 'New computer';
  w.el('workshop-connection-address').value = 'https://new.example.test/';
  w.el('workshop-connection-app').value = 'app';
  w.el('workshop-connection-token').value = 'private-token';
  await w.el('workshop-connection-form').events.submit({preventDefault() {}});
  assert.equal(w.el('workshop-connection-editor').open, false);
  assert.equal(w.el('workshop-connection-dialog').open, true);
  assert.equal(w.el('workshop-connection-token').value, '');
  assert.match(text(w.el('workshop-connection-list')), /New computer/);
  assert.equal(profiles.length, 1);
  w.el('workshop-connection-list').children[0].children[1].events.click();
  await w.el('workshop-connection-forget').events.click();
  assert.equal(w.el('workshop-connection-dialog').open, true);
  assert.equal(w.el('workshop-connection-editor').open, false);
  assert.equal(profiles.length, 0);
  assert.match(text(w.el('workshop-connection-list')), /还没有连接电脑/);
});

test('server disconnect frames reconnect from the applied cursor and clear the recovered warning', async () => {
  const w = await workshop(); await w.send('开始');
  const source = w.sources.at(-1);
  source.emit(w.page(20, [{kind:'delta',id:'answer',role:'assistant',text:'已收到'}]));
  source.onmessage({data:JSON.stringify({kind:'failure',error:{code:'workshop_disconnected',message:'代码工坊连接已中断。'}})});
  assert.equal(source.closed, true);
  assert.equal(w.el('workshop-error').textContent, '代码工坊连接已中断。');
  assert.equal(w.timers.length, 1, 'A server failure must schedule recovery without relying on onerror');
  await w.timers.at(-1)();
  const recovered = w.sources.at(-1);
  assert.notEqual(recovered, source);
  assert.match(recovered.url, /\/operation-1\/20$/);
  assert.equal(w.calls.at(-1).method, 'operation.read');
  assert.equal(w.el('workshop-error').hidden, true, 'A verified operation snapshot recovers progress before stream events arrive');
  await w.el('workshop-refresh').events.click();
  assert.equal(w.el('workshop-error').hidden, true);
  recovered.emit(w.page(30, [{kind:'delta',id:'answer',role:'assistant',text:'继续'}]));
  assert.equal(w.el('workshop-error').hidden, true);
  assert.match(text(w.el('workshop-transcript')), /已收到继续/);
  const timers = w.timers.length;
  source.onerror();
  assert.equal(w.timers.length, timers, 'An old stream cannot schedule another reconnect');
  recovered.onerror();
  const retry = w.timers.at(-1);
  w.context.window.hakoWorkshop.reset();
  const calls = w.calls.length, sources = w.sources.length;
  await retry();
  assert.equal(w.calls.length, calls, 'A queued reconnect cannot read after logout');
  assert.equal(w.sources.length, sources);
});

test('reconnection reads missed progress before subscribing from the latest cursor', async () => {
  const w = await workshop(); await w.send('开始');
  const source = w.sources.at(-1);
  source.emit(w.page(20, [{kind:'delta',id:'answer',role:'assistant',text:'已收到'}]));
  const api = w.context.api;
  w.context.api = async (...args) => args[2]?.method === 'operation.read'
    ? {kind:'result',result:w.page(40, [{kind:'delta',id:'answer',role:'assistant',text:'恢复后的进度'}])}
    : api(...args);
  source.onerror();
  await w.timers.at(-1)();
  assert.equal(w.el('workshop-error').hidden, true);
  assert.match(w.sources.at(-1).url, /\/operation-1\/40$/);
  assert.match(text(w.el('workshop-transcript')), /已收到恢复后的进度/);
  w.sources.at(-1).emit(w.page(40, [{kind:'delta',id:'answer',role:'assistant',text:'恢复后的进度'}]));
  assert.equal((text(w.el('workshop-transcript')).match(/恢复后的进度/g) || []).length, 1);
});

test('failed progress reads retain the warning and still reconnect the operation stream', async () => {
  const w = await workshop(); await w.send('开始');
  const api = w.context.api;
  w.context.api = async (...args) => args[2]?.method === 'operation.read'
    ? {kind:'failure',error:{code:'workshop_disconnected',message:'任务进度尚未恢复。'}}
    : api(...args);
  const source = w.sources.at(-1);
  source.onerror();
  await w.timers.at(-1)();
  const recovered = w.sources.at(-1);
  assert.notEqual(recovered, source);
  assert.equal(w.el('workshop-error').hidden, false);
  assert.equal(w.el('workshop-error').textContent, '任务进度尚未恢复。');
  recovered.emit(w.page(20, []));
  assert.equal(w.el('workshop-error').hidden, true);
});

test('workshop commands submit explicit execution settings and read independent task logs', async () => {
  const w = await workshop();
  await w.el('workshop-commands-open').events.click();
  w.el('workshop-command-name').value = '运行测试';
  w.el('workshop-command-text').value = 'go test ./...';
  w.el('workshop-command-timeout').value = '120';
  await w.el('workshop-command-form').events.submit({preventDefault() {}}); await tick();
  const call = w.calls.find(item => item.method === 'commands.start');
  assert.equal(call.params.command, 'go test ./...');
  assert.equal(call.params.timeoutSeconds, 120);
  assert.equal(call.params.allowBackgroundProcesses, false);
  assert.equal(call.params.applicationId, 'app');
  assert.equal(w.el('workshop-command-output').textContent, 'tests passed');
  await w.el('workshop-command-refresh').events.click();
  assert.equal(w.el('workshop-command-output').textContent, 'tests passed');
  assert.match(w.el('workshop-command-task-state').textContent, /退出码 0/);
  w.context.window.hakoWorkshop.reset();
  assert.equal(w.el('workshop-command-text').value, '');
});

test('streaming updates keep an in-progress approval answer intact', async () => {
  const w = await workshop(); await w.send('开始');
  const source = w.sources.at(-1), page = w.page(10, []);
  page.approvals = [{id:'approval',kind:'question',detail:'补充信息',questions:[{id:'q1',question:'选择实现方式',options:[]}]}];
  source.emit(page);
  const input = w.el('workshop-question-answer');
  input.value = '正在输入的回答'; input.events.input();
  source.emit({...page,cursor:20,events:[{kind:'delta',id:'answer',role:'assistant',text:'继续输出'}]});
  assert.equal(w.el('workshop-approvals').children.length, 0);
  assert.equal(w.el('workshop-question-panel').hidden, false);
  assert.equal(input.value, '正在输入的回答');
});

test('pinned questions paginate without touching the composer, send all answers together and keep draft images', async () => {
  const w=await workshop();await w.send('开始');
  const api=w.context.api;
  w.context.api=async (...args)=>{
    const frame=args[2];
    if(frame?.method==='message.queue'){w.calls.push(frame);return {kind:'result',result:{id:frame.params.requestId,revision:1,state:'queued'}};}
    if(frame?.method==='message.steer'){w.calls.push(frame);return {kind:'result',result:{state:'steered'}};}
    return api(...args);
  };
  w.el('workshop-message').value='不要覆盖的草稿';w.el('workshop-message').events.input();
  const image={kind:'file',type:'image/png',getAsFile:()=>({name:'draft.png',size:1})};
  w.el('workshop-message').events.paste({clipboardData:{items:[image],getData:()=>''},preventDefault(){}});
  await until(()=>w.el('workshop-attachments').children.length===1);
  const page=w.page(10,[{id:'question',questionId:'question-group',kind:'item',role:'assistant',text:'需要你确认',questions:[
    {title:'选择外观',options:['浅色','深色']},{title:'补充说明',options:[]}
  ]}]);
  const source=w.sources.at(-1);source.emit(page);
  assert.equal(w.el('workshop-question-panel').hidden,false);
  assert.equal(w.el('workshop-question-page').textContent,'1 / 2');
  await w.el('workshop-question-options').children[1].events.click();
  assert.equal(w.el('workshop-question-answer').value,'深色');
  assert.equal(w.el('workshop-question-send').disabled,true);
  w.el('workshop-question-next').events.click();
  w.el('workshop-question-answer').value='保留现有入口';w.el('workshop-question-answer').events.input();
  source.emit({...page,cursor:20,events:[]});
  assert.equal(w.el('workshop-question-answer').value,'保留现有入口');
  w.el('workshop-question-prev').events.click();
  assert.equal(w.el('workshop-question-answer').value,'深色');
  // Options remain usable after pagination and streaming redraws.
  await w.el('workshop-question-options').children[0].events.click();
  assert.equal(w.el('workshop-question-answer').value,'浅色');
  assert.equal(w.el('workshop-message').value,'不要覆盖的草稿');
  await w.el('workshop-question-send').events.click();await tick();
  const reply=w.calls.find(call=>call.method==='message.queue');
  assert.equal(reply.params.questionId,'question-group');
  assert.equal(reply.params.message,'选择外观\n浅色\n\n补充说明\n保留现有入口');
  assert.deepEqual([...reply.params.imageIds],[]);
  assert.equal('collaborationMode' in reply.params,false,'Answers inherit the active task mode');
  assert.ok(w.calls.some(call=>call.method==='message.steer'));
  assert.equal(w.el('workshop-message').value,'不要覆盖的草稿');
  assert.equal(w.el('workshop-attachments').children.length,1);
  assert.equal(w.el('workshop-question-panel').hidden,true);
});

test('failed pinned answers retain their own retry request without consuming the main draft', async () => {
  const question={id:'question',kind:'item',role:'assistant',text:'请确认',questions:[{title:'如何处理？',options:['继续']}]};
  const w=await workshop([question]);
  w.el('workshop-message').value='保留消息';w.el('workshop-message').events.input();
  await w.el('workshop-question-options').children[0].events.click();
  w.failNextSend();await w.el('workshop-question-send').events.click();await tick();
  assert.equal(w.el('workshop-question-panel').hidden,false);
  assert.equal(w.el('workshop-question-send').textContent,'重试发送');
  assert.equal(w.el('workshop-question-answer').value,'继续');
  assert.equal(w.el('workshop-message').value,'保留消息');
  await w.el('workshop-question-send').events.click();await tick();
  const sends=w.calls.filter(call=>call.method==='turn.start');
  assert.equal(sends.length,2);assert.equal(sends[0].params.requestId,sends[1].params.requestId);
  assert.equal(sends[1].params.questionId,'question');
  assert.equal(w.el('workshop-message').value,'保留消息');
  assert.equal(w.el('workshop-question-panel').hidden,true);
});

test('approval questions send their answer map from the pinned panel and never send a chat message', async () => {
  const w=await workshop();await w.send('开始');
  const source=w.sources.at(-1),page=w.page(10,[],'waiting');
  page.approvals=[{id:'approval',kind:'question',detail:'确认配置',questions:[{id:'name',question:'叫什么？',options:[]},{id:'color',question:'颜色？',options:['绿色']}]}];
  source.emit(page);
  w.el('workshop-question-answer').value='Sora';w.el('workshop-question-answer').events.input();
  w.el('workshop-question-next').events.click();await w.el('workshop-question-options').children[0].events.click();
  await w.el('workshop-question-send').events.click();await tick();
  const reply=w.calls.find(call=>call.method==='approval.reply');
  assert.deepEqual(JSON.parse(JSON.stringify(reply.params.answers)),{name:'Sora',color:'绿色'});
  assert.equal(w.calls.filter(call=>call.method==='turn.start').length,1);
  assert.equal(w.calls.filter(call=>call.method==='message.queue').length,0);
  assert.equal(w.el('workshop-question-panel').hidden,true);
});

test('switching conversations hides another conversation questions and restores its answers on return', async () => {
  const w=await workshop([{id:'q',kind:'item',role:'assistant',text:'确认',questions:[{title:'问题？',options:[]}]}]);
  w.el('workshop-question-answer').value='待发送回答';w.el('workshop-question-answer').events.input();
  await descendants(w.el('workshop-projects'),'workshop-project-new')[0].events.click({preventDefault(){},stopPropagation(){}});
  assert.equal(w.el('workshop-question-panel').hidden,true);
  await descendants(w.el('workshop-projects'),'workshop-session')[0].events.click();
  assert.equal(w.el('workshop-question-answer').value,'待发送回答');
  w.context.window.hakoWorkshop.reset();
  assert.equal(w.el('workshop-question-panel').hidden,true);
  assert.equal(w.el('workshop-question-answer').value,'');
});


test('pasted images use the attachment upload flow while text paste remains native', async () => {
  const w = await workshop();
  const file = {name:'clipboard.png',size:100};
  const image = {kind:'file',type:'image/png',getAsFile:() => file};
  let prevented = false;
  w.el('workshop-message').events.paste({clipboardData:{items:[image],getData:() => ''},preventDefault() { prevented = true; }});
  assert.equal(prevented, true);
  assert.equal(w.el('workshop-send').disabled, true, 'Cannot send while the image is processing');
  await until(() => w.el('workshop-attachments').children.length === 1);
  await w.send('查看图片');
  assert.equal(w.uploads.length, 1);
  assert.deepEqual([...w.calls.find(call => call.method === 'turn.start').params.imageIds], [w.uploads[0].id]);
  assert.equal(w.el('workshop-attachments').children.length, 0);
  prevented = false;
  w.el('workshop-message').events.paste({clipboardData:{items:[image],getData:() => 'text'},preventDefault() { prevented = true; }});
  assert.equal(prevented, false, 'Mixed clipboard content keeps normal text insertion');
  await until(() => w.el('workshop-attachments').children.length === 1);
  w.el('workshop-attachments').children[0].children[1].events.click();
  assert.equal(w.el('workshop-attachments').children.length, 0);
});

test('image messages appear locally before upload succeeds and retry keeps the same image and send IDs', async () => {
  const w=await workshop(),image={kind:'file',type:'image/png',getAsFile:()=>({name:'preview.png',size:1})};
  w.el('workshop-message').events.paste({clipboardData:{items:[image],getData:()=>''},preventDefault(){}});
  await until(()=>w.el('workshop-attachments').children.length===1);
  const localURL=w.el('workshop-attachments').children[0].children[0].children[0].src,files=[];
  let failed=true;
  w.context.window.hakoWorkshopConnection.upload=async (pc,file)=>{files.push(file.id);if(failed)throw new Error('图片上传中断');return file.id;};
  await w.send('带图片的消息');
  const images=descendants(w.el('workshop-transcript'),'workshop-message-images');
  assert.equal(images.length,1);assert.equal(images[0].children[0].children[0].src,localURL);
  images[0].children[0].events.click();
  assert.equal(w.el('workshop-preview-dialog').open,true,'An image waiting for upload retry can still be previewed');
  assert.equal(w.el('workshop-attachments').children.length,0);
  assert.equal(w.revoked.includes(localURL),false);
  failed=false;await w.retry();
  assert.equal(files[0],files[1]);
  assert.equal(w.calls.find(call=>call.method==='turn.start').params.imageIds[0],files[0]);
  assert.equal(w.revoked.includes(localURL),true);
  assert.equal(descendants(w.el('workshop-transcript'),'workshop-message user').length,1);
  w.context.window.hakoWorkshop.reset();
});

test('unsent image previews stay local, preserve the draft and release their independent URL on close', async () => {
  const w = await workshop(), image = {kind:'file',type:'image/png',getAsFile:() => ({name:'draft.png',size:1})};
  w.el('workshop-message').value = '尚未发送的草稿'; w.el('workshop-message').events.input();
  w.el('workshop-message').events.paste({clipboardData:{items:[image],getData:() => ''},preventDefault() {}});
  await until(() => w.el('workshop-attachments').children.length === 1);
  const attachment = w.el('workshop-attachments').children[0], originalURL = attachment.children[0].children[0].src;
  attachment.children[0].events.click();
  const previewURL = w.el('workshop-preview-frame').src;
  assert.equal(w.el('workshop-preview-dialog').open,true);
  assert.equal(w.el('workshop-preview-title').textContent,'draft.png');
  assert.notEqual(previewURL,originalURL,'Removing or sending a draft cannot revoke its open preview');
  assert.equal(w.el('workshop-message').value,'尚未发送的草稿');
  assert.equal(w.uploads.length,0);
  assert.equal(w.calls.filter(call => ['image.read','turn.start','message.queue'].includes(call.method)).length,0);
  attachment.children[1].events.click();
  assert.equal(w.el('workshop-attachments').children.length,0);
  assert.ok(w.revoked.includes(originalURL));
  assert.equal(w.revoked.includes(previewURL),false);
  w.el('workshop-preview-dialog').close(); w.el('workshop-preview-dialog').events.close();
  assert.ok(w.revoked.includes(previewURL));
  w.context.window.hakoWorkshop.reset();
});

test('pasting more than three images reports the existing attachment limit', async () => {
  const w = await workshop();
  const image = {kind:'file',type:'image/png',getAsFile:() => ({name:'image.png',size:1})};
  w.el('workshop-message').events.paste({clipboardData:{items:[image,image,image,image],getData:() => ''},preventDefault() {}});
  await tick();
  assert.equal(w.el('workshop-attachments').children.length, 0);
  assert.match(w.el('error').textContent || w.el('workshop-error').textContent || '', /三张/);
});


test('session settings persist in the browser and are restored on reopening', async () => {
  const storage = new Map(), first = await workshop(undefined, [], storage);
  first.el('workshop-permission').value = 'ask'; first.el('workshop-permission').events.change();
  first.el('workshop-delivery').value = 'steer'; first.el('workshop-delivery').events.change();
  first.el('workshop-session-name').value = 'saved name'; first.el('workshop-session-name').events.input();
  const second = await workshop(undefined, [], storage);
  assert.equal(second.el('workshop-permission').value, 'ask');
  assert.equal(second.el('workshop-delivery').value, 'steer');
  assert.equal(second.el('workshop-session-name').value, 'saved name');
});

test('plan mode is saved per conversation and new conversations start unchecked', async () => {
  const storage=new Map(),w=await workshop(undefined,[],storage);
  assert.equal(w.el('workshop-plan-mode').checked,false);
  w.el('workshop-plan-mode').checked=true;w.el('workshop-plan-mode').events.change();
  const reopened=await workshop(undefined,[],storage);
  assert.equal(reopened.el('workshop-plan-mode').checked,true);
  await descendants(w.el('workshop-projects'),'workshop-project-new')[0].events.click({preventDefault(){},stopPropagation(){}});
  assert.equal(w.el('workshop-plan-mode').checked,false);
  await descendants(w.el('workshop-projects'),'workshop-session')[0].events.click();
  assert.equal(w.el('workshop-plan-mode').checked,true);
});

test('plan mode is captured at submission and an uncertain retry keeps it after the checkbox changes', async () => {
  const w=await workshop();
  w.el('workshop-plan-mode').checked=true;w.el('workshop-plan-mode').events.change();
  w.failNextSend();await w.send('先讨论方案');
  assert.equal(w.calls.find(call=>call.method==='turn.start').params.collaborationMode,'plan');
  assert.equal(w.el('workshop-plan-mode').disabled,false,'The next message mode can be changed while a receipt is pending');
  w.el('workshop-plan-mode').checked=false;w.el('workshop-plan-mode').events.change();
  await w.retry();
  const requests=w.calls.filter(call=>call.method==='turn.start');
  assert.equal(requests.length,2);
  assert.equal(requests[1].params.collaborationMode,'plan');
  assert.equal(requests[1].params.requestId,requests[0].params.requestId);
  await w.send('开始实现');
  assert.equal(w.calls.find(call=>call.method==='message.queue').params.collaborationMode,'default');
});

test('unchecked mode explicitly restores default and mode conflicts keep a plan message queued', async () => {
  const storage=new Map([['hako.workshop.defaults.v1',JSON.stringify({delivery:'steer'})]]),w=await workshop(undefined,[],storage);
  await w.send('普通任务');
  assert.equal(w.calls.find(call=>call.method==='turn.start').params.collaborationMode,'default');
  const api=w.context.api;
  w.context.api=async (...args)=>{
    const frame=args[2];
    if(frame?.method==='message.queue'){w.calls.push(frame);return {kind:'result',result:{id:frame.params.requestId,revision:0,state:'queued'}};}
    if(frame?.method==='message.steer')throw new Error('模式不同，消息仍在队列中',{cause:'codex_mode_conflict'});
    return api(...args);
  };
  w.el('workshop-plan-mode').checked=true;w.el('workshop-plan-mode').events.change();
  await w.send('下一轮先做计划');
  assert.equal(w.calls.find(call=>call.method==='message.queue').params.collaborationMode,'plan');
  assert.equal(w.el('workshop-retry').hidden,true);
  assert.match(w.el('workshop-send-status').textContent,/消息已接收，未能自动追加/);
  assert.equal(w.calls.filter(call=>call.method==='turn.start').length,1);
});

test('Enter sends while modifier and composition Enter preserve text entry', async () => {
  const w = await workshop();
  for (const flags of [{shiftKey:true}, {isComposing:true}, {keyCode:229}]) {
    let prevented = false;
    w.el('workshop-message').events.keydown({key:'Enter', ...flags, preventDefault() { prevented = true; }});
    assert.equal(prevented, false);
  }
  for (const flags of [{metaKey:true}, {ctrlKey:true}]) {
    const field = w.el('workshop-message'); field.value = 'AB'; field.selectionStart = 1; field.selectionEnd = 1; let prevented = false;
    field.events.keydown({key:'Enter', ...flags, preventDefault() { prevented = true; }});
    assert.equal(prevented, true); assert.equal(field.value, 'A\nB');
  }
  w.el('workshop-message').value = 'hello'; let prevented = false;
  w.el('workshop-message').events.keydown({key:'Enter', preventDefault() { prevented = true; }});
  await tick();
  assert.equal(prevented, true);
  assert.ok(w.calls.some(call => call.method === 'turn.start'));
});


test('global auto steer queues first and uses the returned message revision', async () => {
  const storage = new Map([['hako.workshop.defaults.v1', JSON.stringify({delivery:'steer'})]]);
  const w = await workshop(undefined, [], storage);
  await w.send('开始'); w.sources.at(-1).emit(w.page(10, []));
  const api = w.context.api;
  w.context.api = async (...args) => {
    if (args[2]?.method === 'message.queue') { w.calls.push({method:'message.queue',params:args[2].params}); return {kind:'result',result:{id:args[2].params.requestId, revision:0, state:'queued'}}; }
    if (args[2]?.method === 'message.steer') { w.calls.push({method:'message.steer',params:args[2].params}); return {kind:'result',result:{state:'steered'}}; }
    return api(...args);
  };
  await w.send('追加');
  const queued = w.calls.find(call => call.method === 'message.queue'), steered = w.calls.find(call => call.method === 'message.steer');
  assert.ok(queued && steered); assert.equal(steered.params.messageId, queued.params.requestId); assert.equal(steered.params.revision, 0);
  assert.equal(w.el('workshop-send-status').textContent, '');
});

test('session delivery overrides the global default, can follow it again and stays isolated from new sessions', async () => {
  const storage = new Map([['hako.workshop.defaults.v1',JSON.stringify({delivery:'steer'})]]);
  const w = await workshop(undefined,[],storage), previous = w.context.api;
  await w.send('开始');w.sources.at(-1).emit(w.page(10,[]));
  w.context.api = async (...args) => {
    const frame = args[2];
    if (frame?.method === 'message.queue' || frame?.method === 'message.steer') {
      w.calls.push({method:frame.method,params:frame.params});
      return {kind:'result',result:frame.method === 'message.queue' ? {id:frame.params.requestId,revision:1,state:'queued'} : {state:'steered'}};
    }
    return previous(...args);
  };
  w.el('workshop-message').value = '保留草稿';w.el('workshop-message').events.input();
  w.el('workshop-delivery').value = 'queue';w.el('workshop-delivery').events.change();
  assert.equal(w.el('workshop-message').value,'保留草稿');
  assert.equal(w.el('workshop-send').textContent,'排队发送 ↑');
  await w.send('只排队');
  assert.equal(w.calls.filter(call => call.method === 'message.steer').length,0);
  w.el('workshop-delivery').value = '';w.el('workshop-delivery').events.change();
  assert.equal(w.el('workshop-send').textContent,'追加发送 ↑');
  await w.send('跟随全局追加');
  assert.equal(w.calls.filter(call => call.method === 'message.steer').length,1);
  w.el('workshop-delivery').value = 'queue';w.el('workshop-delivery').events.change();
  await descendants(w.el('workshop-projects'),'workshop-project-new')[0].events.click({preventDefault(){},stopPropagation(){}});
  assert.equal(w.el('workshop-delivery').value,'','Another session follows the global default');
  await descendants(w.el('workshop-projects'),'workshop-session')[0].events.click();
  assert.equal(w.el('workshop-delivery').value,'queue');
  assert.equal(JSON.parse(storage.get('hako.workshop.defaults.v1')).delivery,'steer');
});

test('uncertain automatic steer retries the same steer without resending the queue message', async () => {
  const storage = new Map([['hako.workshop.defaults.v1', JSON.stringify({delivery:'steer'})]]), w = await workshop(undefined, [], storage);
  await w.send('开始'); w.sources.at(-1).emit(w.page(10, []));
  const api = w.context.api; let tries = 0;
  w.context.api = async (...args) => {
    if (args[2]?.method === 'message.queue') { w.calls.push({method:'message.queue',params:args[2].params}); return {kind:'result',result:{id:args[2].params.requestId, revision:0, state:'queued'}}; }
    if (args[2]?.method === 'message.steer') { w.calls.push({method:'message.steer',params:args[2].params}); if (++tries === 1) throw new Error('connection lost'); return {kind:'result',result:{state:'steered'}}; }
    return api(...args);
  };
  await w.send('追加');
  w.el('workshop-delivery').value = 'queue';w.el('workshop-delivery').events.change();
  await w.retry();
  assert.equal(w.calls.filter(call => call.method === 'message.queue').length, 1);
  const attempts = w.calls.filter(call => call.method === 'message.steer'); assert.equal(attempts.length, 2);
  assert.equal(attempts[0].params.requestId, attempts[1].params.requestId);
});


test('adjacent command executions form one expandable group without truncation notices', async () => {
  const w = await workshop([{id:'a',kind:'commandExecution',text:'first',truncated:true},{id:'b',kind:'commandExecution',text:'second',truncated:true},{id:'m',kind:'item',role:'assistant',text:'answer'},{id:'c',kind:'commandExecution',text:'third'}]);
  const transcript = w.el('workshop-transcript'), groups = descendants(transcript,'workshop-message workshop-command-group');
  assert.equal(groups.length,2); assert.match(text(groups[0]),/执行记录.*first.*second/); assert.equal(groups[0].children[1].children.length, 2); assert.doesNotMatch(text(transcript),/内容已截断/);
  assert.equal(transcript.children[0],w.el('workshop-history-more'));
});

test('alternating file changes and commands share one execution record container', async () => {
  const entries = [
    {id:'file-one',kind:'fileChange',text:'web/index.html\n完整修改一'},
    {id:'command-one',kind:'commandExecution',text:'pwsh.exe -Command node --check workshop.js\n检查通过'},
    {id:'file-two',kind:'fileChange',text:'tests/web-workshop.test.cjs\n完整修改二'},
    {id:'command-two',kind:'commandExecution',text:'pwsh.exe -Command node --test tests\n测试通过'},
    {id:'file-three',kind:'fileChange',text:'web/workshop.js\n完整修改三'}
  ].map(entry => ({...entry,turnId:'round'}));
  const w = await workshop(entries), transcript = w.el('workshop-transcript');
  const groups = descendants(transcript, 'workshop-message workshop-command-group');
  assert.equal(groups.length, 1);
  assert.equal(groups[0].children[0].textContent, '执行记录');
  const records = descendants(groups[0], 'workshop-tool-entry');
  assert.equal(records.length, 5);
  assert.deepEqual(records.map(record => record.children[0].children[0].textContent), entries.map(entry => entry.text.split('\n')[0]));
  assert.deepEqual(records.map(record => record.children[0].children[1].textContent), entries.map(entry => entry.text));
  assert.ok(records.every(record => !record.children[0].open));
});

test('execution grouping respects messages, plans, turn IDs and native round boundaries', async () => {
  const record = (id, turnId = 'first', kind = 'commandExecution') => ({id,kind,turnId,text:id});
  const w = await workshop([
    record('a'),record('b','first','fileChange'),
    {id:'reply',kind:'item',role:'assistant',text:'继续执行'},record('c'),executionPlan('first'),
    record('d','first','fileChange'),{id:'user',kind:'item',role:'user',text:'补充要求'},record('e'),record('f','next'),
    {id:'turn-next',kind:'turn',turnId:'next',turn:{id:'next',state:'completed'}},record('g','next','fileChange')
  ]);
  const groups = descendants(w.el('workshop-transcript'), 'workshop-message workshop-command-group');
  assert.deepEqual(groups.map(group => descendants(group,'workshop-tool-entry').length), [2,1,1,1,1,1]);
});

test('file expansion survives streamed record updates without expanding neighboring commands', async () => {
  const file = {id:'file',kind:'fileChange',turnId:'round',text:'workshop.js\n原始修改'};
  const w = await workshop([file]); await w.send('继续');
  let record = descendants(w.el('workshop-transcript'), 'workshop-tool-entry')[0];
  record.children[0].open = true; record.children[0].events.toggle();
  emitPlanPage(w,1,'round',[{...file,text:'workshop.js\n新的完整修改'},{id:'cmd',kind:'commandExecution',turnId:'round',text:'node --test'}]);
  const records = descendants(w.el('workshop-transcript'), 'workshop-tool-entry');
  assert.equal(records[0].children[0].open,true);
  assert.equal(records[0].children[0].children[1].textContent,'workshop.js\n新的完整修改');
  assert.equal(records[1].children[0].open,false);
});

test('HTML source changes and file links remain execution records without creating prototype cards', async () => {
  const artifact = {id:'a'.repeat(24),name:'preview',path:'C:/Code/hako/work/preview.html',threadId:'thread-1'};
  const w = await workshop([
    {id:'cmd',kind:'commandExecution',text:'生成原型'},
    {id:'file',kind:'fileChange',text:artifact.path},
    {id:'check',kind:'commandExecution',role:'assistant',text:prototypeRef(artifact.path)},
    {id:'code',kind:'item',role:'assistant',text:'修改了 [index.html](' + artifact.path + ')'}
  ],[artifact]);
  const groups = descendants(w.el('workshop-transcript'),'workshop-message workshop-command-group');
  assert.equal(groups.length,1);
  const records = descendants(groups[0],'workshop-tool-entry');
  assert.equal(records[1].children[0].open,false);
  assert.equal(records[1].children.length,1);
  assert.equal(descendants(w.el('workshop-transcript'),'workshop-artifact-card').length,0);
  assert.match(text(w.el('workshop-transcript')),/index.html/);
});

test('sidechat uses the same mixed execution groups and preserves expansion on updates', async () => {
  const w = await sideFixture(); await w.openSide(); await w.sendSide('侧聊任务');
  const source = w.sources.find(source => source.url.includes('side-operation'));
  const emit = (cursor,events) => source.emit({...w.page(cursor,events),operation:{id:'side-operation',threadId:'side-thread',turnId:'side-round',state:'running'}});
  const file = {id:'file',kind:'fileChange',turnId:'side-round',text:'workshop.js\n修改'};
  emit(1,[file,{id:'command',kind:'commandExecution',turnId:'side-round',text:'node --check'}]);
  let groups = descendants(w.el('workshop-sidechat-transcript'),'workshop-message workshop-command-group');
  assert.equal(groups.length,1);
  const details = descendants(groups[0],'workshop-tool-entry')[0].children[0]; details.open=true; details.events.toggle();
  emit(2,[{...file,text:'workshop.js\n更新修改'}]);
  groups = descendants(w.el('workshop-sidechat-transcript'),'workshop-message workshop-command-group');
  assert.equal(descendants(groups[0],'workshop-tool-entry')[0].children[0].open,true);
});


test('session list loads the next page when its navigation reaches the bottom', async () => {
  const w = await workshop(), original = w.context.api;
  const sidebar = w.el('workshop-sidebar'); sidebar.scrollHeight = 500; sidebar.clientHeight = 100; sidebar.scrollTop = 0;
  let pages = 0;
  w.context.api = async (...args) => {
    if (args[2]?.method === 'applications.list') {
      const cursor = args[2].params.cursor; pages++;
      return {kind:'result',result:{applications:[{id:'app',name:'hako'}],sessions:[{id:cursor?'second':'first',title:cursor?'第二条':'第一条',applicationId:'app',state:'completed',lastSentAt:1}],nextCursor:cursor?null:'next-page'}};
    }
    return original(...args);
  };
  await w.el('workshop-refresh').events.click(); await tick(); assert.equal(pages, 1);
  sidebar.scrollTop = 400; sidebar.events.scroll(); await tick();
  assert.equal(pages, 2); assert.match(text(w.el('workshop-projects')), /第一条.*第二条/);
});

test('active session tab only displays running sessions and hides the archived filter', async () => {
  const w = await workshop();
  w.el('workshop-tab-active').events.click();
  assert.equal(w.el('workshop-archive-label').hidden, true);
  assert.doesNotMatch(text(w.el('workshop-projects')), /修复菜单/);
  w.el('workshop-tab-all').events.click();
  assert.equal(w.el('workshop-archive-label').hidden, false);
  assert.match(text(w.el('workshop-projects')), /修复菜单/);
});


test('completed unread sessions remain in active list until their result is opened', async () => {
  const storage = new Map([['hako.workshop.read.v1:' + JSON.stringify(['PC','thread-2']), 'in-progress']]), w = await workshop(undefined, [], storage), original = w.context.api;
  w.context.api = async (...args) => {
    if (args[2]?.method === 'applications.list') return {kind:'result',result:{applications:[{id:'app',name:'hako'}],sessions:[{id:'thread-2',title:'刚完成',applicationId:'app',state:'completed',completionId:'turn-2',updatedAt:Math.floor(Date.now()/1000),lastSentAt:2}],nextCursor:null}};
    if (args[2]?.method === 'history.read') return {kind:'result',result:{entries:[{id:'answer',kind:'item',role:'assistant',text:'结果'}],artifacts:[],nextCursor:null,completionId:'turn-2'}};
    return original(...args);
  };
  await w.el('workshop-refresh').events.click(); await tick();
  w.el('workshop-tab-active').events.click(); assert.match(text(w.el('workshop-projects')),/刚完成.*未读/);
  const group=w.el('workshop-projects').children[0], row=group.children.find(child=>child.className==='workshop-session');
  await row.events.click(); await tick();
  assert.match(text(w.el('workshop-projects')),/刚完成/); assert.doesNotMatch(text(w.el('workshop-projects')),/未读/);
  assert.equal(storage.get('hako.workshop.read.v1:' + JSON.stringify(['PC','thread-2'])),'turn-2');
});


test('completed results stay unread when the transcript is not at the latest message', async () => {
  const storage = new Map([['hako.workshop.read.v1:' + JSON.stringify(['PC','thread-2']), 'in-progress']]), w = await workshop(undefined, [], storage), original = w.context.api;
  w.context.api = async (...args) => {
    if (args[2]?.method === 'applications.list') return {kind:'result',result:{applications:[{id:'app',name:'hako'}],sessions:[{id:'thread-2',title:'新结果',applicationId:'app',state:'completed',completionId:'turn-2',updatedAt:Math.floor(Date.now()/1000),lastSentAt:2}],nextCursor:null}};
    if (args[2]?.method === 'history.read') return {kind:'result',result:{entries:[{id:'answer',kind:'item',role:'assistant',text:'结果'}],artifacts:[],nextCursor:null,completionId:'turn-2'}};
    return original(...args);
  };
  await w.el('workshop-refresh').events.click(); await tick(); w.el('workshop-tab-active').events.click();
  const row = w.el('workshop-projects').children[0].children.find(child => child.className === 'workshop-session');
  const transcript = w.el('workshop-transcript'); transcript.scrollHeight=500; transcript.clientHeight=100; transcript.scrollTop=0;
  await row.events.click(); await tick();
  assert.match(text(w.el('workshop-projects')),/新结果.*未读/);
  transcript.scrollTop=400; transcript.events.scroll();
  assert.match(text(w.el('workshop-projects')),/新结果/); assert.doesNotMatch(text(w.el('workshop-projects')),/未读/);
});


test('previously unseen historical completions are not marked unread', async () => {
  const storage = new Map(), w = await workshop(undefined, [], storage), original = w.context.api;
  w.context.api = async (...args) => args[2]?.method === 'applications.list'
    ? {kind:'result',result:{applications:[{id:'app',name:'hako'}],sessions:[{id:'old-thread',title:'历史结果',applicationId:'app',state:'completed',completionId:'old-turn',lastSentAt:1}],nextCursor:null}}
    : original(...args);
  await w.el('workshop-refresh').events.click(); await tick(); w.el('workshop-tab-active').events.click();
  assert.doesNotMatch(text(w.el('workshop-projects')), /历史结果|未读/);
  assert.equal(storage.get('hako.workshop.read.v1:' + JSON.stringify(['PC','old-thread'])),'old-turn');
});


test('a result completed after the browser baseline remains unread even when first seen completed', async () => {
  const storage = new Map(), w = await workshop(undefined, [], storage), original = w.context.api;
  const baseline = Number(storage.get('hako.workshop.read-baseline.v1:' + JSON.stringify('PC')));
  w.context.api = async (...args) => args[2]?.method === 'applications.list'
    ? {kind:'result',result:{applications:[{id:'app',name:'hako'}],sessions:[{id:'new-thread',title:'稍后完成',applicationId:'app',state:'completed',completionId:'new-turn',updatedAt:baseline+1,lastSentAt:1}],nextCursor:null}}
    : original(...args);
  await w.el('workshop-refresh').events.click(); await tick(); w.el('workshop-tab-active').events.click();
  assert.match(text(w.el('workshop-projects')), /稍后完成.*未读/);
});

test('unread badges expire after twelve hours from the session update without marking it read', async () => {
  const now = Math.floor(Date.now()/1000), lifetime = 12*60*60;
  const cases = [
    {id:'recent',updatedAt:now-lifetime+1,unread:true},
    {id:'boundary',updatedAt:now-lifetime,unread:true},
    {id:'expired',updatedAt:now-lifetime-1,unread:false},
    {id:'no-time',unread:false},
    {id:'invalid-time',updatedAt:NaN,unread:false},
    {id:'already-read',updatedAt:now,read:'latest',unread:false},
    {id:'running',updatedAt:now-lifetime-1,state:'running',unread:false}
  ];
  const key = id => 'hako.workshop.read.v1:' + JSON.stringify(['PC',id]);
  const storage = new Map(cases.map(item => [key(item.id),item.read || 'in-progress']));
  const w = await workshop(undefined,[],storage), original = w.context.api;
  vm.runInContext(`Date.now = () => ${now*1000}`,w.context);
  w.context.api = async (...args) => args[2]?.method === 'applications.list'
    ? {kind:'result',result:{applications:[{id:'app',name:'hako'}],sessions:cases.map(item => ({
        ...item,title:item.id,applicationId:'app',state:item.state || 'completed',completionId:'latest',lastSentAt:now
      })),nextCursor:null}} : original(...args);
  await w.el('workshop-refresh').events.click(); await tick();
  for (const item of cases) {
    const row = descendants(w.el('workshop-projects'),'workshop-session').find(row => row.title === item.id);
    assert.ok(row,'Expired sessions remain in all sessions');
    assert.equal(text(row).includes('未读'),item.unread,item.id);
    assert.equal(storage.get(key(item.id)),item.read || 'in-progress','Expiry does not write an artificial read receipt');
  }
  assert.match(text(descendants(w.el('workshop-projects'),'workshop-session').find(row => row.title === 'running')),/执行中/);
});

test('the existing refresh timer clears expired unread badges even while the network read is pending', async () => {
  const now = Math.floor(Date.now()/1000), key = 'hako.workshop.read.v1:' + JSON.stringify(['PC','expiring']);
  const storage = new Map([[key,'in-progress']]), w = await workshop(undefined,[],storage), original = w.context.api;
  vm.runInContext(`Date.now = () => ${now*1000}`,w.context);
  w.context.api = async (...args) => args[2]?.method === 'applications.list'
    ? {kind:'result',result:{applications:[{id:'app',name:'hako'}],sessions:[{
        id:'expiring',title:'即将过期',applicationId:'app',state:'completed',completionId:'latest',updatedAt:now-12*60*60+1,lastSentAt:now
      }],nextCursor:null}} : original(...args);
  await w.el('workshop-refresh').events.click(); await tick();
  assert.match(text(w.el('workshop-projects')),/即将过期.*未读/);
  vm.runInContext(`Date.now = () => ${(now+2)*1000}`,w.context);
  w.context.api = async () => new Promise(() => {});
  w.intervals.filter(timer => timer.delay === 20000).at(-1).callback();
  assert.match(text(w.el('workshop-projects')),/即将过期/);
  assert.doesNotMatch(text(w.el('workshop-projects')),/未读/);
  assert.equal(storage.get(key),'in-progress');
});


test('active sessions include running or updated within thirty minutes, excluding older unread results', async () => {
  const w = await workshop(), original = w.context.api, now = Math.floor(Date.now()/1000);
  w.context.api = async (...args) => args[2]?.method === 'applications.list'
    ? {kind:'result',result:{applications:[{id:'app',name:'hako'}],sessions:[
        {id:'r',title:'正在运行',applicationId:'app',state:'running',updatedAt:now-7200,lastSentAt:3},
        {id:'n',title:'最近更新',applicationId:'app',state:'completed',updatedAt:now-1790,completionId:'new',lastSentAt:2},
        {id:'o',title:'较早结果',applicationId:'app',state:'completed',updatedAt:now-1810,completionId:'old',lastSentAt:1}],nextCursor:null}}
    : original(...args);
  await w.el('workshop-refresh').events.click(); await tick(); w.el('workshop-tab-active').events.click();
  assert.match(text(w.el('workshop-projects')), /正在运行/); assert.match(text(w.el('workshop-projects')), /最近更新/);
  assert.doesNotMatch(text(w.el('workshop-projects')), /较早结果/);
});

test('projects follow iOS latest activity and remembered ties, while archived browsing preserves active order', async () => {
  const storage = new Map([['hako.workshop.projects.v1:' + JSON.stringify('PC'),JSON.stringify({order:['c','b','a'],seen:['a-1','b-1','c-1']})]]);
  const w = await workshop(undefined,[],storage), original = w.context.api;
  const apps = ['a','b','c','empty'].map(id => ({id,name:id,path:'C:/Code/'+id}));
  const active = [{id:'a-1',applicationId:'a',updatedAt:500,lastSentAt:10},
    {id:'b-1',applicationId:'b',updatedAt:100,lastSentAt:200},{id:'c-1',applicationId:'c',updatedAt:200,lastSentAt:50}];
  let extra = [];
  w.context.api = async (...args) => args[2]?.method === 'applications.list'
    ? {kind:'result',result:{applications:apps,sessions:(args[2].params.archived
        ? [{id:'archived',applicationId:'b',updatedAt:9000,lastSentAt:9000}] : [...active,...extra])
      .map(session => ({...session,title:session.id,state:'completed'})),nextCursor:null}} : original(...args);
  const order = () => descendants(w.el('workshop-projects'),'workshop-project').map(group => group.children[0].children[0].textContent);
  await w.el('workshop-refresh').events.click(); await tick();
  assert.deepEqual(order(),['a','c','b','empty'],'Project activity uses max(updatedAt,lastSentAt), then remembered order');
  w.el('workshop-archived').checked = true; w.el('workshop-archived').events.change(); await tick(); await tick();
  assert.deepEqual(order(),['a','c','b','empty']);
  w.el('workshop-archived').checked = false; w.el('workshop-archived').events.change(); await tick(); await tick();
  extra = [{id:'empty-new',applicationId:'empty',updatedAt:10000,lastSentAt:10000}];
  await w.el('workshop-refresh').events.click(); await tick();
  assert.deepEqual(order(),['empty','a','c','b'],'A newly active project moves to the front');
  const saved = JSON.parse(storage.get('hako.workshop.projects.v1:' + JSON.stringify('PC')));
  assert.equal(saved.order[0],'empty'); assert.ok(saved.seen.includes('empty-new'));
  extra = [];
  await w.el('workshop-refresh').events.click(); await tick();
  assert.deepEqual(order(),['a','c','b','empty'],'Refreshing unchanged projects does not promote them again');
});

test('later catalog pages can update project activity without resetting remembered tie order', async () => {
  const w = await workshop(), original = w.context.api;
  const apps = ['a','b'].map(id => ({id,name:id,path:'C:/Code/'+id}));
  w.context.api = async (...args) => args[2]?.method === 'applications.list'
    ? {kind:'result',result:{applications:apps,sessions:[args[2].params.cursor
      ? {id:'b-old',applicationId:'b',title:'older',state:'completed',updatedAt:500,lastSentAt:50}
      : {id:'a-new',applicationId:'a',title:'newer',state:'completed',updatedAt:200,lastSentAt:200}],nextCursor:args[2].params.cursor ? null : 'older'}} : original(...args);
  await w.el('workshop-refresh').events.click(); await tick();
  const sidebar = w.el('workshop-sidebar'); sidebar.scrollHeight=500; sidebar.clientHeight=100; sidebar.scrollTop=400;
  sidebar.events.scroll(); await tick(); await tick();
  assert.deepEqual(descendants(w.el('workshop-projects'),'workshop-project').map(group => group.children[0].children[0].textContent),['b','a']);
});

test('session order follows iOS draft, running or unread, then read priorities and reorders as those change', async () => {
  const now = Math.floor(Date.now()/1000), storage = new Map();
  const records = [
    {id:'read-new',lastSentAt:100}, {id:'read-b',lastSentAt:40}, {id:'read-a',lastSentAt:40},
    {id:'unread',lastSentAt:30}, {id:'running',lastSentAt:20,state:'running'}, {id:'draft',lastSentAt:10},
    {id:'expired',lastSentAt:200,updatedAt:now-12*60*60-1}
  ].map(session => ({title:session.id,applicationId:'app',updatedAt:now,state:'completed',completionId:'latest',...session}));
  for (const session of records) storage.set('hako.workshop.read.v1:' + JSON.stringify(['PC',session.id]),['unread','expired'].includes(session.id) ? 'in-progress' : 'latest');
  const w = await workshop(undefined,[],storage), original = w.context.api;
  w.context.api = async (...args) => args[2]?.method === 'applications.list'
    ? {kind:'result',result:{applications:[{id:'app',name:'hako'}],sessions:records,nextCursor:null}}
    : args[2]?.method === 'history.read' ? {kind:'result',result:{entries:[],artifacts:[],completionId:'latest',nextCursor:null}} : original(...args);
  const rows = () => descendants(w.el('workshop-projects'),'workshop-session');
  const order = () => rows().map(row => row.title);
  await w.el('workshop-refresh').events.click(); await tick();
  const normal = ['unread','running','expired','read-new','read-a','read-b','draft'];
  assert.deepEqual(order(),normal,'Running and unread share one priority; updatedAt does not reorder sessions');
  await rows().find(row => row.title === 'draft').events.click();
  w.el('workshop-message').value = '草稿'; w.el('workshop-message').events.input();
  assert.deepEqual(order(),['draft',...normal.slice(0,-1)]);
  w.el('workshop-message').value = '  \n '; w.el('workshop-message').events.input();
  assert.deepEqual(order(),normal,'Whitespace does not count as a draft');
  w.el('workshop-message').events.paste({clipboardData:{items:[{kind:'file',type:'image/png',getAsFile:() => ({name:'draft.png',size:1})}],getData:() => ''},preventDefault(){}});
  await tick(); await tick();
  assert.equal(order()[0],'draft','An image-only draft has the same priority as a text draft');
  w.el('workshop-attachments').children[0].children[1].events.click(); await tick();
  assert.deepEqual(order(),normal);
  await rows().find(row => row.title === 'unread').events.click();
  assert.deepEqual(order(),['running','expired','read-new','read-a','read-b','unread','draft']);
  records.find(session => session.id === 'running').state = 'completed';
  await w.el('workshop-refresh').events.click(); await tick();
  assert.deepEqual(order(),['expired','read-new','read-a','read-b','unread','running','draft']);
  assert.equal(records.find(session => session.id === 'draft').lastSentAt,10,'Draft and read changes do not rewrite sending time');
});

test('all and active tabs keep independent project folding, including delayed toggle events', async () => {
  const w = await workshop(), original = w.context.api, now = Math.floor(Date.now()/1000);
  w.context.api = async (...args) => args[2]?.method === 'applications.list'
    ? {kind:'result',result:{applications:[{id:'app',name:'hako'}],sessions:[{id:'thread-1',title:'修复菜单',applicationId:'app',state:'running',updatedAt:now,lastSentAt:now}],nextCursor:null}} : original(...args);
  await w.el('workshop-refresh').events.click(); await tick();
  const group = () => descendants(w.el('workshop-projects'),'workshop-project')[0];
  const all = group(); all.open=false; all.events.toggle();
  w.el('workshop-tab-active').events.click(); assert.equal(group().open,true);
  const active = group(); active.open=false; active.events.toggle();
  w.el('workshop-tab-all').events.click(); assert.equal(group().open,false);
  const reopened = group(); reopened.open=true; reopened.events.toggle();
  w.el('workshop-tab-active').events.click(); assert.equal(group().open,false);
  all.events.toggle();
  group().open=true; group().events.toggle();
  w.el('workshop-tab-all').events.click(); assert.equal(group().open,false,'A detached all-tab toggle affects only the all tab');
  w.el('workshop-tab-active').events.click(); assert.equal(group().open,true);
});

test('the context ring shows remaining occupancy, keeps newest statistics and clears unknown or compacted values', async () => {
  const usage = {usedTokens:4000,modelContextWindow:16000,updatedAt:1000};
  const w = await workshop(undefined,[],new Map(),{contextUsage:usage});
  assert.equal(w.el('workshop-context-toggle').attributes['aria-label'],'上下文剩余 75%');
  assert.equal(w.el('workshop-context-ring').attributes['stroke-dasharray'],'75 100');
  assert.match(w.el('workshop-context-used').textContent,/已用 4k \/ 16k tokens · 25%/);
  await w.send('继续');
  const emit = incoming => w.sources.at(-1).emit({...w.page(0,[]),operation:{id:'operation-1',threadId:'thread-1',state:'running',contextUsage:incoming}});
  emit({usedTokens:13600,modelContextWindow:16000,updatedAt:2000});
  assert.equal(w.el('workshop-context').attributes['data-level'],'high');
  assert.equal(w.el('workshop-context-toggle').attributes['aria-label'],'上下文剩余 15%');
  emit({...usage,updatedAt:1500});
  assert.equal(w.el('workshop-context-toggle').attributes['aria-label'],'上下文剩余 15%','An older head page cannot replace live usage');
  emit({usedTokens:null,modelContextWindow:null,updatedAt:3000});
  assert.equal(w.el('workshop-context-progress').hidden,true);
  assert.equal(w.el('workshop-context-toggle').attributes['aria-label'],'上下文暂无统计');
  assert.equal(w.el('workshop-context-used').textContent,'尚未收到上下文统计');
  emit({usedTokens:20000,modelContextWindow:16000,updatedAt:4000});
  assert.equal(w.el('workshop-context-remaining').textContent,'剩余 0 tokens');
  assert.equal(w.el('workshop-context-progress').value,1);
  emit({usedTokens:0,modelContextWindow:16000,updatedAt:5000});
  assert.equal(w.el('workshop-context-toggle').attributes['aria-label'],'上下文剩余 100%','A measured zero is distinct from missing statistics');
});

test('opening context details reads only head metadata, preserves transcript position, and retains stats on failure', async () => {
  const w = await workshop(undefined,[],new Map(),{contextUsage:{usedTokens:4000,modelContextWindow:16000,updatedAt:1000}}), previous = w.context.api;
  const target = w.el('workshop-transcript'), children = [...target.children]; target.scrollTop=23;
  let release, fail = false;
  w.context.api = async (...args) => {
    if (args[2]?.method !== 'history.read') return previous(...args);
    assert.equal(args[2].params.threadId,'thread-1'); assert.equal(args[2].params.cursor,undefined);
    if (fail) throw new Error('read failed');
    return new Promise(resolve => {release = () => resolve({kind:'result',result:{threadId:'thread-1',entries:[{id:'unmerged',kind:'item',role:'assistant',text:'不要合入'}],nextCursor:'not-followed',contextUsage:{usedTokens:8000,modelContextWindow:16000,updatedAt:2000}}});});
  };
  const details = w.el('workshop-context'); details.open=true; details.events.toggle();
  assert.equal(w.el('workshop-context-updated').textContent,'正在更新…');
  release(); await tick();
  assert.equal(w.el('workshop-context-toggle').attributes['aria-expanded'],'true');
  assert.equal(w.el('workshop-context-toggle').attributes['aria-label'],'上下文剩余 50%');
  assert.deepEqual(target.children,children); assert.equal(target.scrollTop,23);
  assert.doesNotMatch(text(target),/不要合入/);
  fail=true; details.open=false; details.events.toggle(); details.open=true; details.events.toggle(); await tick();
  assert.equal(w.el('workshop-context-error').hidden,false);
  assert.equal(w.el('workshop-context-toggle').attributes['aria-label'],'上下文剩余 50%');
  await descendants(w.el('workshop-projects'),'workshop-project-new')[0].events.click({preventDefault(){},stopPropagation(){}});
  assert.equal(details.open,false); assert.equal(details.hidden,true);
});

test('the compact menu starts the existing compact operation and preserves the draft without sending a user message', async () => {
  const w = await workshop(), previous = w.context.api;
  w.el('workshop-message').value='压缩后继续编辑'; w.el('workshop-message').events.input();
  let compact;
  w.context.api = async (...args) => {
    if (args[2]?.method !== 'thread.compact') return previous(...args);
    compact={...args[2],passive:args[3]};
    return {kind:'result',result:{id:compact.params.requestId,threadId:'thread-1',state:'starting',contextUsage:{usedTokens:null,modelContextWindow:null,updatedAt:2000}}};
  };
  assert.equal(w.el('workshop-compact').disabled,false);
  await w.el('workshop-compact').events.click();
  assert.equal(compact.params.threadId,'thread-1'); assert.equal(compact.params.applicationId,'app'); assert.equal(compact.params.permission,'auto');
  assert.equal(compact.passive,false); assert.equal(compact.params.previous,undefined);
  assert.equal(w.el('workshop-message').value,'压缩后继续编辑');
  assert.match(text(w.el('workshop-transcript')),/已有内容/);
  assert.equal(descendants(w.el('workshop-transcript'),'workshop-message user').length,0);
  assert.equal(w.calls.some(call => ['turn.start','message.queue'].includes(call.method)),false);
  assert.equal(w.sources.at(-1).url,`/direct/${compact.params.requestId}/0`);
  assert.equal(w.el('workshop-compact').disabled,true);
  w.sources.at(-1).emit({cursor:1,events:[{id:'compact-completed',kind:'notice',text:'上下文压缩已完成。'}],operation:{id:compact.params.requestId,threadId:'thread-1',state:'completed'},approvals:[],artifacts:[],followups:[]});
  await tick();
  assert.match(text(w.el('workshop-transcript')),/上下文压缩已完成/);
  assert.equal(w.el('workshop-compact').disabled,false);
});

test('an uncertain compact request can only be retried explicitly with the same ID', async () => {
  const w = await workshop(), previous = w.context.api, attempts=[];
  w.context.api = async (...args) => {
    if (args[2]?.method !== 'thread.compact') return previous(...args);
    attempts.push(args[2].params);
    if (attempts.length === 1) throw new Error('connection lost');
    return {kind:'result',result:{id:args[2].params.requestId,threadId:'thread-1',state:'starting'}};
  };
  await w.el('workshop-compact').events.click();
  assert.equal(attempts.length,1); assert.match(w.el('workshop-error').textContent,/结果待确认/);
  assert.equal(w.el('workshop-compact').textContent,'重试压缩上下文');
  assert.equal(w.el('workshop-send').disabled,true);
  await w.send('不能在压缩结果未确认时发送'); assert.equal(w.calls.some(call => call.method==='turn.start'),false);
  await w.el('workshop-compact').events.click();
  assert.equal(attempts.length,2); assert.deepEqual(attempts[0],attempts[1]);
  assert.equal(w.el('workshop-compact').textContent,'压缩上下文');
});

test('compact refuses active or queued work and a definite rejection restores the previous conversation', async () => {
  const w = await workshop(); await w.send('任务');
  const previous = w.context.api; let compacts = 0;
  w.context.api = async (...args) => {
    if (args[2]?.method === 'thread.compact') {compacts++;throw new Error('仍在忙',{cause:'codex_busy'});}
    return previous(...args);
  };
  assert.equal(w.el('workshop-compact').disabled,true); await w.el('workshop-compact').events.click(); assert.equal(compacts,0);
  const source=w.sources.at(-1);
  source.emit({...w.page(1,[],'completed'),followups:[{id:'queue',state:'paused'}]}); await tick();
  assert.equal(w.el('workshop-compact').disabled,true);
  source.emit(w.page(2,[],'completed')); await tick();
  assert.equal(w.el('workshop-compact').disabled,false);
  await w.el('workshop-compact').events.click();
  assert.equal(compacts,1); assert.equal(w.el('workshop-error').textContent,'仍在忙');
  assert.equal(w.el('workshop-send').disabled,false); assert.equal(w.sources.at(-1).url,'/direct/operation-1/2');
  assert.match(text(w.el('workshop-transcript')),/任务/);
});

async function sideFixture(storage = new Map(), options = {}) {
  const w = await workshop(undefined, [], storage, options), original = w.context.api;
  const sideCalls = [], sideEvents = [], records = [];
  let failure = false, steerFailure = false;
  w.context.api = async (...args) => {
    const f = args[2];
    if (!f) return original(...args);
    if (f.method === 'sidechat.list') { sideCalls.push(f); return {kind:'result',result:{sessions:records,nextCursor:null}}; }
    if (f.method === 'turn.start' && (f.params.parentThreadId || f.params.threadId?.startsWith('side-'))) {
      sideCalls.push(f);
      if (failure) { failure = false; throw new Error('fixture sidechat connection lost'); }
      if (!records.length) records.push({id:'side-thread',parentThreadId:'thread-1',title:'独立讨论',state:'running',operationId:'side-operation'});
      return {kind:'result',result:{id:'side-operation',threadId:'side-thread',state:'running'}};
    }
    if (f.method === 'history.read' && f.params.threadId === 'side-thread') {
      sideCalls.push(f); return {kind:'result',result:{threadId:'side-thread',parentThreadId:'thread-1',entries:sideEvents,artifacts:[],nextCursor:null,operationId:'side-operation'}};
    }
    if (f.method === 'operation.read' && f.params.operationId === 'side-operation') {
      sideCalls.push(f); return {kind:'result',result:{cursor:f.params.cursor,events:[],hasMore:false,operation:{id:'side-operation',threadId:'side-thread',state:'running'},approvals:[],followups:[]}};
    }
    if (['message.queue','message.steer','turn.stop','approval.reply'].includes(f.method) && f.params.operationId === 'side-operation') {
      sideCalls.push(f);
      if (f.method === 'message.steer' && steerFailure) { steerFailure = false; throw new Error('fixture steer connection lost'); }
      return {kind:'result',result:f.method === 'message.queue'?{id:'side-queue',revision:2,state:'queued'}:{state:'steered'}};
    }
    return original(...args);
  };
  w.openSide = async () => { w.el('workshop-sidechat-toggle').events.click(); await tick(); await tick(); };
  w.sendSide = async message => { w.el('workshop-sidechat-message').value = message; w.el('workshop-sidechat-message').events.input(); w.el('workshop-sidechat-compose').events.submit({preventDefault() {}}); await tick(); await tick(); };
  return {...w,sideCalls,sideEvents,records,failSide() {failure=true;},failSteer() {steerFailure=true;}};
}

test('collapsed sidechat badge counts active sessions across pages and clears when switching conversations', async () => {
  const w = await workshop(), previous = w.context.api;
  w.context.api = async (...args) => {
    const frame = args[2];
    if (frame?.method !== 'sidechat.list') return previous(...args);
    const session = (id,state,parentThreadId='thread-1') => ({id,state,parentThreadId});
    return {kind:'result',result:frame.params.cursor
      ? {sessions:[session('second','waiting'),session('first','running'),session('done','completed')],nextCursor:null}
      : {sessions:[session('first','running'),session('foreign','running','other-parent')],nextCursor:'page-2'}};
  };
  w.context.window.hakoWorkshop.setVisible(true);await tick();await tick();
  assert.equal(w.el('workshop-sidechat-body').hidden,true);
  assert.equal(w.el('workshop-sidechat-badge').textContent,'2');
  assert.equal(w.el('workshop-sidechat-badge').hidden,false);
  assert.equal(w.calls.filter(call => call.method === 'history.read').length,1,'Counting sidechats does not load their transcripts');
  await descendants(w.el('workshop-projects'),'workshop-project-new')[0].events.click({preventDefault(){},stopPropagation(){}});
  assert.equal(w.el('workshop-sidechat-badge').hidden,true);
  assert.equal(w.el('workshop-plan-badge').hidden,true);
  await descendants(w.el('workshop-projects'),'workshop-session')[0].events.click();await tick();
  assert.equal(w.el('workshop-sidechat-badge').textContent,'2');
});

test('sidechat badge follows live completion and a delayed list cannot restore stale activity', async () => {
  const w = await sideFixture();await w.openSide();await w.sendSide('开始讨论');
  assert.equal(w.el('workshop-sidechat-badge').textContent,'1');
  const source = w.sources.find(source => source.url.includes('side-operation')), previous = w.context.api;
  let finish;
  w.context.api = async (...args) => args[2]?.method === 'sidechat.list' ? new Promise(resolve => { finish = resolve; }) : previous(...args);
  w.context.window.hakoWorkshop.setVisible(true);await tick();
  source.emit({...w.page(1,[],'completed'),operation:{id:'side-operation',threadId:'side-thread',state:'completed'}});
  assert.equal(w.el('workshop-sidechat-badge').hidden,true);
  finish({kind:'result',result:{sessions:[{id:'side-thread',parentThreadId:'thread-1',state:'running'}],nextCursor:null}});
  await tick();await tick();
  assert.equal(w.el('workshop-sidechat-badge').hidden,true);
});

test('sidechat renders a submitted message immediately and keeps it while the network is pending', async () => {
  const w=await sideFixture();await w.openSide();
  const api=w.context.api;let release;
  w.context.api=async (...args)=>args[0]==='session'?new Promise(resolve=>{release=()=>resolve({csrfToken:'token'});}):api(...args);
  w.el('workshop-sidechat-message').value='侧聊立即显示';
  w.el('workshop-sidechat-message').events.keydown({key:'Enter',preventDefault(){}});
  assert.equal(w.el('workshop-sidechat-message').value,'');
  assert.match(text(w.el('workshop-sidechat-transcript')),/侧聊立即显示.*发送中/);
  assert.equal(w.sideCalls.filter(frame=>frame.method==='turn.start').length,0);
  release();await tick();await tick();
  assert.equal(descendants(w.el('workshop-sidechat-transcript'),'workshop-message user').length,1);
});

test('sidechat opens beside the main conversation and creates an independent parent fork', async () => {
  const w = await sideFixture();
  w.el('workshop-message').value = '主会话草稿'; w.el('workshop-message').events.input();
  await w.openSide();
  assert.equal(w.el('workshop-plan-body').hidden,true);
  assert.equal(w.el('workshop-sidechat-body').hidden,false);
  assert.equal(w.sideCalls[0].method,'sidechat.list');
  assert.equal(w.sideCalls[0].params.threadId,'thread-1');
  await w.sendSide('讨论实现方案');
  const request=w.sideCalls.find(f=>f.method==='turn.start');
  assert.equal(request.params.parentThreadId,'thread-1');
  assert.equal(request.params.threadId,undefined);
  assert.equal(request.params.worktreeId,undefined);
  assert.equal(request.params.permission,'ask');
  assert.equal(w.el('workshop-message').value,'主会话草稿');
  assert.match(text(w.el('workshop-transcript')),/已有内容/);
  assert.equal(w.el('workshop-title').textContent,'修复菜单');
  assert.ok(w.sources.some(source=>source.url.includes('side-operation')));
  assert.equal(w.el('workshop-sidechat-message').value,'');
});

test('sidechat streams and stopping are isolated from the main operation and resume at their own cursor', async () => {
  const w = await sideFixture(); await w.send('主任务');
  const main=w.sources.find(source=>source.url.includes('operation-1'));
  await w.openSide(); await w.sendSide('侧聊任务');
  const side=w.sources.find(source=>source.url.includes('side-operation'));
  side.emit({cursor:7,events:[{id:'side-answer',kind:'item',role:'assistant',text:'侧聊回复'}],hasMore:false,operation:{id:'side-operation',threadId:'side-thread',state:'running'}});
  assert.match(text(w.el('workshop-sidechat-transcript')),/侧聊回复/);
  assert.doesNotMatch(text(w.el('workshop-transcript')),/侧聊回复/);
  w.el('workshop-sidechat-toggle').events.click();
  assert.equal(side.closed,true); assert.notEqual(main.closed,true);
  await w.openSide();
  assert.equal(w.sources.at(-1).url,'/direct/side-operation/7');
  await w.el('workshop-sidechat-stop').events.click(); await tick();
  assert.ok(w.sideCalls.some(f=>f.method==='turn.stop'&&f.params.operationId==='side-operation'));
  assert.equal(w.calls.filter(f=>f.method==='turn.stop').length,0);
});

test('uncertain sidechat forks persist across reload and retry the same request without another fork', async () => {
  const storage=new Map(), first=await sideFixture(storage); await first.openSide(); first.failSide(); await first.sendSide('不确定的侧聊');
  const accepted=first.sideCalls.find(f=>f.method==='turn.start').params;
  assert.equal(first.el('workshop-sidechat-retry').hidden,false);
  assert.equal(first.el('workshop-sidechat-message').value,'');
  assert.match(text(first.el('workshop-sidechat-transcript')),/不确定的侧聊.*重试/);
  const second=await sideFixture(storage); await second.openSide();
  assert.equal(second.sideCalls.filter(f=>f.method==='turn.start').length,0,'Opening never replays a write');
  assert.equal(second.el('workshop-sidechat-message').value,'');
  assert.match(text(second.el('workshop-sidechat-transcript')),/不确定的侧聊.*重试/);
  await second.el('workshop-sidechat-retry').events.click(); await tick(); await tick();
  const retried=second.sideCalls.find(f=>f.method==='turn.start').params;
  assert.deepEqual(JSON.parse(JSON.stringify(retried)),JSON.parse(JSON.stringify(accepted)));
  assert.equal(second.el('workshop-sidechat-retry').hidden,true);
});

test('automatic steer in a sidechat retries the steer without duplicating the queued message', async () => {
  const w=await sideFixture(new Map([['hako.workshop.defaults.v1',JSON.stringify({delivery:'steer'})]]));
  await w.openSide(); await w.sendSide('第一条'); w.failSteer(); await w.sendSide('追加讨论');
  assert.equal(w.sideCalls.filter(f=>f.method==='message.queue').length,1);
  assert.equal(w.el('workshop-sidechat-retry').hidden,false);
  await w.el('workshop-sidechat-retry').events.click(); await tick();
  const steers=w.sideCalls.filter(f=>f.method==='message.steer');
  assert.equal(steers.length,2); assert.equal(steers[0].params.requestId,steers[1].params.requestId);
  assert.equal(w.sideCalls.filter(f=>f.method==='message.queue').length,1);
});

test('sidechat delivery follows the parent session override and updates its send label immediately', async () => {
  const w = await sideFixture();await w.openSide();await w.sendSide('讨论');
  assert.equal(w.el('workshop-sidechat-send').textContent,'排队发送 ↑');
  w.el('workshop-delivery').value = 'steer';w.el('workshop-delivery').events.change();
  assert.equal(w.el('workshop-sidechat-send').textContent,'追加发送 ↑');
  await w.sendSide('立即追加');
  assert.equal(w.sideCalls.filter(call => call.method === 'message.steer').length,1);
  w.el('workshop-delivery').value = '';w.el('workshop-delivery').events.change();
  assert.equal(w.el('workshop-sidechat-send').textContent,'排队发送 ↑');
  w.el('workshop-default-delivery').value = 'steer';
  w.el('workshop-defaults-form').events.submit({preventDefault(){}});
  assert.equal(w.el('workshop-delivery').value,'');
  assert.equal(w.el('workshop-sidechat-send').textContent,'追加发送 ↑','Following the global default remains dynamic');
});

test('sidechat drafts restore locally and quoting appends to the main draft without sending', async () => {
  const storage=new Map(), first=await sideFixture(storage); await first.openSide();
  first.el('workshop-sidechat-message').value='保留的侧聊草稿'; first.el('workshop-sidechat-message').events.input();
  const w=await sideFixture(storage); await w.openSide(); assert.equal(w.el('workshop-sidechat-message').value,'保留的侧聊草稿');
  await w.sendSide('讨论');
  w.el('workshop-message').value='原有主草稿'; w.el('workshop-message').events.input();
  w.sources.find(source=>source.url.includes('side-operation')).emit({cursor:1,events:[{id:'suggestion',kind:'item',role:'assistant',text:'侧聊建议'}],hasMore:false,operation:{id:'side-operation',threadId:'side-thread',state:'running'}});
  const row=w.el('workshop-sidechat-transcript').children.find(item=>text(item).includes('侧聊建议'));
  await row.children.find(item=>item.textContent==='引用到主会话').events.click();
  assert.equal(w.el('workshop-message').value,'原有主草稿\n\n来自侧聊的建议：\n\n侧聊建议');
  assert.equal(w.calls.filter(f=>f.method==='turn.start').length,0);
});

test('sidechat history keeps an accepted local question before a reply even when the question is outside the history page', async () => {
  const w=await sideFixture();
  w.sideEvents.push({id:'side-final',kind:'item',role:'assistant',text:'侧聊答案'});
  await w.openSide(); await w.sendSide('侧聊问题');
  const rows=w.el('workshop-sidechat-transcript').children.filter(child=>child.tag==='article');
  assert.match(text(rows[0]),/侧聊问题/);
  assert.match(text(rows[1]),/侧聊答案/);
  const request=w.sideCalls.find(item=>item.method==='turn.start');
  w.sideEvents.unshift({id:request.params.requestId,kind:'item',role:'user',text:'侧聊问题'});
  await w.el('workshop-sidechat-refresh').events.click(); await tick();
  assert.equal(w.el('workshop-sidechat-transcript').children.filter(child=>child.tag==='article').length,2,'Canonical history replaces the local question without duplication');
});

async function steerTimeline(side) {
  const storage = new Map([['hako.workshop.defaults.v1',JSON.stringify({delivery:'steer'})]]);
  const w = side ? await sideFixture(storage) : await workshop([],[],storage);
  if (side) await w.openSide();
  const send = message => side ? w.sendSide(message) : w.send(message);
  await send('原始任务');
  const operation = side ? 'side-operation' : 'operation-1', thread = side ? 'side-thread' : 'thread-1';
  let cursor = 0;
  const emit = events => w.sources.filter(source => source.url.includes(operation) && !source.closed).at(-1).emit({
    cursor:++cursor,events,hasMore:false,operation:{id:operation,threadId:thread,turnId:'steer-round',state:'running'},approvals:[],artifacts:[],followups:[]});
  emit([{id:'before-steer',kind:'item',role:'assistant',text:'补充前的进度',turnId:'steer-round',startedAtMs:1000}]);
  const transcript = () => w.el(side ? 'workshop-sidechat-transcript' : 'workshop-transcript');
  const messages = () => transcript().children.filter(row => row.tag === 'article').map(row => {
    const body = row.children.find(child => ['workshop-message-text','workshop-markdown'].includes(child.className));
    return body ? text(body).trim() : '';
  });
  const refresh = async () => { await w.el(side ? 'workshop-sidechat-refresh' : 'workshop-refresh').events.click(); await tick(); await tick(); };
  const previous = w.context.api;
  let history = [], receipt;
  w.context.api = async (...args) => {
    const frame = args[2];
    if (frame?.method === 'message.queue' && frame.params.operationId === operation) {
      receipt = frame.params.requestId;
      return {kind:'result',result:{id:receipt,revision:0,state:'queued'}};
    }
    if (frame?.method === 'message.steer' && frame.params.operationId === operation) return {kind:'result',result:{state:'steered'}};
    if (frame?.method === 'history.read' && frame.params.threadId === thread)
      return {kind:'result',result:{entries:history,artifacts:[],nextCursor:'older',operationId:operation}};
    return previous(...args);
  };
  const reply = {id:'after-steer',kind:'item',role:'assistant',text:'补充后的回复',turnId:'steer-round',startedAtMs:3000};
  return {...w,send,emit,messages,refresh,reply,receipt:()=>receipt,
    history:entries => {history = entries;}, transcript};
}

for (const side of [false,true]) {
  const label = side ? 'sidechat' : 'main conversation';
  test(`${label} keeps a pending steer before replies through acknowledgement and retry`, async () => {
    const w = await steerTimeline(side), previous = w.context.api;
    let reject, finish, attempts = 0;
    w.context.api = async (...args) => {
      if (args[2]?.method === 'message.steer') {
        attempts++;
        return new Promise((resolve, fail) => { reject = fail; finish = () => resolve({kind:'result',result:{state:'steered'}}); });
      }
      return previous(...args);
    };
    const sending = w.send('中途补充'); await tick(); await tick();
    w.emit([w.reply]);
    assert.deepEqual(w.messages(),['原始任务','补充前的进度','中途补充','补充后的回复']);
    w.history([w.reply]); await w.refresh();
    assert.deepEqual(w.messages(),['原始任务','补充前的进度','中途补充','补充后的回复']);
    reject(new Error('connection lost')); await sending; await tick();
    assert.match(text(w.transcript()),/重试/);
    const retry = w.el(side ? 'workshop-sidechat-retry' : 'workshop-retry').events.click(); await tick();
    assert.equal(attempts,2); finish(); await retry; await tick(); await tick();
    assert.deepEqual(w.messages(),['原始任务','补充前的进度','中途补充','补充后的回复']);
  });

  test(`${label} preserves steer order across partial history, canonical echoes and stale queue events`, async () => {
    const w = await steerTimeline(side);
    await w.send('中途补充');
    w.emit([{id:w.receipt(),kind:'followup',role:'user',state:'steered',text:'中途补充'},w.reply]);
    const expected = ['原始任务','补充前的进度','中途补充','补充后的回复'];
    assert.deepEqual(w.messages(),expected);
    w.history([w.reply]); await w.refresh();
    assert.deepEqual(w.messages(),expected,'A reply-only history page must not jump ahead of the live prompt');
    const canonical = {id:w.receipt(),replacesId:'native-steer',kind:'item',role:'user',text:'中途补充',turnId:'steer-round',startedAtMs:2000};
    // Native history is completion-ordered. The canonical prompt participates in start-time ordering.
    w.history([w.reply,canonical]); await w.refresh();
    assert.deepEqual(w.messages(),expected);
    w.emit([{id:w.receipt(),kind:'followup',role:'user',state:'queued',text:'中途补充'},
      {...w.reply,text:'补充后的回复继续',startedAtMs:4000}]);
    assert.deepEqual(w.messages(),[...expected.slice(0,-1),'补充后的回复继续']);
    const prompt = w.transcript().children.find(row => row.tag === 'article' && text(row).includes('中途补充'));
    assert.doesNotMatch(text(prompt),/排队中|已追加/,'A stale followup must not replace the canonical user record');
    await w.refresh();
    assert.deepEqual(w.messages(),[...expected.slice(0,-1),'补充后的回复继续']);
  });

  test(`${label} keeps successive steers and ongoing earlier output in their existing slots`, async () => {
    const w = await steerTimeline(side);
    await w.send('第一次补充'); const first = w.receipt();
    w.emit([w.reply]);
    await w.send('第二次补充'); const second = w.receipt();
    assert.notEqual(first,second);
    const final = {...w.reply,id:'second-reply',text:'第二次补充的回复',startedAtMs:5000};
    w.emit([{id:'before-steer',kind:'delta',role:'assistant',turnId:'steer-round',text:'继续输出'},final]);
    const expected = ['原始任务','补充前的进度继续输出','第一次补充','补充后的回复','第二次补充','第二次补充的回复'];
    assert.deepEqual(w.messages(),expected,'Continuing an earlier output does not move it behind either steer');
    const prompt = (id,message,start) => ({id,kind:'item',role:'user',turnId:'steer-round',text:message,startedAtMs:start});
    w.history([final,prompt(second,'第二次补充',4000),w.reply,prompt(first,'第一次补充',2000)]);
    await w.refresh(); await w.refresh();
    assert.deepEqual(w.messages(),expected,'Repeated history sync neither reverses nor duplicates successive steers');
  });
}

test('sidechat drawer closes by backdrop on narrow layouts and resets cleanly on logout', async () => {
  const w=await sideFixture(new Map(),{narrow:true}); await w.openSide(); await w.sendSide('侧聊');
  const source=w.sources.find(item=>item.url.includes('side-operation'));
  assert.equal(w.el('workshop-plan-backdrop').hidden,false);
  w.el('workshop-plan-backdrop').events.click(); assert.equal(source.closed,true);
  assert.equal(w.el('workshop-sidechat-body').hidden,true);
  assert.equal(w.el('workshop-sidechat-toggle').focused,true);
  await w.openSide(); w.context.window.hakoWorkshop.reset();
  assert.equal(w.el('workshop-sidechat-message').value,'');
  assert.doesNotMatch(text(w.el('workshop-sidechat-transcript')),/侧聊任务|侧聊回复|独立讨论/);
  assert.equal(w.el('workshop-sidechat-compose').hidden,true);
});

test('sidechat list errors stop automatic reads and retain an explicit refresh', async () => {
  const w=await sideFixture(),previous=w.context.api; let attempts=0;
  w.context.api=async (...args)=>{if(args[2]?.method==='sidechat.list'){attempts++;throw new Error('侧聊列表暂时不可用');}return previous(...args);};
  await w.openSide(); await tick(); await tick();
  assert.equal(attempts,1);
  assert.match(w.el('workshop-sidechat-error').textContent,/暂时不可用/);
  assert.equal(w.el('workshop-sidechat-refresh').disabled,false);
  await w.el('workshop-sidechat-refresh').events.click(); assert.equal(attempts,2);
});

test('late sidechat reads after switching computer cannot restore the old discussion', async () => {
  const w=await sideFixture(),previous=w.context.api; let finish;
  w.context.api=async (...args)=>args[2]?.method==='sidechat.list'?new Promise(resolve=>{finish=resolve;}):previous(...args);
  w.el('workshop-sidechat-toggle').events.click(); await tick();
  w.context.window.hakoWorkshopConnection.list=()=>[{id:'other',name:'Other',address:'https://other.example.test/'}];
  w.el('workshop-connection-open').events.click();
  w.el('workshop-connection-list').children[0].children[0].events.click();
  finish({kind:'result',result:{sessions:[{id:'side-old',parentThreadId:'thread-1',title:'旧电脑的侧聊'}],nextCursor:null}}); await tick();
  assert.doesNotMatch(text(w.el('workshop-sidechat-transcript')),/旧电脑的侧聊/);
  assert.equal(w.el('workshop-sidechat-compose').hidden,true);
});

test('sidechat Enter sends, modified Enter inserts a newline, and composition Enter never sends', async () => {
  const w=await sideFixture(); await w.openSide();
  const input=w.el('workshop-sidechat-message'); input.value='问题';
  input.events.keydown({key:'Enter',isComposing:true,preventDefault(){assert.fail('Composition was prevented');}});
  input.events.keydown({key:'Enter',metaKey:true,preventDefault(){}});
  assert.equal(input.value,'问题\n');
  assert.equal(w.sideCalls.filter(f=>f.method==='turn.start').length,0);
  input.events.keydown({key:'Enter',preventDefault(){}}); await tick(); await tick();
  assert.equal(w.sideCalls.filter(f=>f.method==='turn.start').length,1);
});

test('reopening sidechat while its old history read is pending still resumes its event stream', async () => {
  const w=await sideFixture(),previous=w.context.api; let finish,reads=0;
  w.records.push({id:'side-thread',parentThreadId:'thread-1',title:'讨论',state:'running',operationId:'side-operation'});
  w.context.api=async (...args)=>args[2]?.method==='history.read'&&args[2].params.threadId==='side-thread'&&++reads===1?
    new Promise(resolve=>{finish=resolve;}):previous(...args);
  await w.openSide(); assert.ok(finish);
  w.el('workshop-sidechat-toggle').events.click(); await w.openSide();
  finish({kind:'result',result:{entries:[],artifacts:[],nextCursor:null}}); await tick(); await tick();
  assert.ok(w.sources.some(source=>source.url.includes('side-operation')&&!source.closed));
});

test('sidechat clarification answers target only the child operation and preserve typed answers across updates', async () => {
  const w=await sideFixture(); await w.openSide(); await w.sendSide('讨论');
  const source=w.sources.find(item=>item.url.includes('side-operation'));
  const approval={id:'child-question',kind:'question',detail:'选择讨论方向',questions:[{id:'direction',question:'哪一项？',options:['界面','接口']}]};
  const page=cursor=>({cursor,events:[],hasMore:false,operation:{id:'side-operation',threadId:'side-thread',state:'waiting'},approvals:[approval]});
  source.emit(page(1));
  const input=w.el('workshop-sidechat-question-answer');
  input.value='接口';input.events.input();source.emit(page(2));
  assert.equal(input.value,'接口');
  assert.equal(w.el('workshop-sidechat-question-panel').hidden,false);
  await w.el('workshop-sidechat-question-send').events.click(); await tick();
  const reply=w.sideCalls.find(item=>item.method==='approval.reply');
  assert.equal(reply.params.operationId,'side-operation');
  assert.equal(reply.params.answers.direction,'接口');
  assert.equal(w.el('workshop-sidechat-approvals').children.length,0);
});

test('sidechat native questions are pinned and answered independently of both conversation drafts', async () => {
  const w=await sideFixture();await w.openSide();await w.sendSide('讨论');
  w.el('workshop-message').value='主会话草稿';w.el('workshop-message').events.input();
  w.el('workshop-sidechat-message').value='侧聊草稿';w.el('workshop-sidechat-message').events.input();
  const source=w.sources.find(item=>item.url.includes('side-operation'));
  source.emit({cursor:10,events:[{id:'side-question',kind:'item',role:'assistant',text:'确认讨论方向',questions:[{title:'先看哪里？',options:['接口']}]}],hasMore:false,
    operation:{id:'side-operation',threadId:'side-thread',state:'running'},approvals:[]});
  assert.equal(w.el('workshop-sidechat-question-panel').hidden,false);
  await w.el('workshop-sidechat-question-options').children[0].events.click();
  await w.el('workshop-sidechat-question-send').events.click();await tick();await tick();
  const reply=w.sideCalls.find(frame=>frame.method==='message.queue');
  assert.equal(reply.params.operationId,'side-operation');
  assert.equal(reply.params.questionId,'side-question');
  assert.equal(reply.params.message,'接口');
  assert.equal(w.el('workshop-sidechat-message').value,'侧聊草稿');
  assert.equal(w.el('workshop-message').value,'主会话草稿');
  assert.equal(w.el('workshop-sidechat-question-panel').hidden,true);
});
async function newCatalogFixture(withThread = true) {
  const w=await workshop(),original=w.context.api,created=[]; let indexed=[],held=null,hold=false;
  w.context.api=async (...args)=>{
    const frame=args[2];
    if(frame?.method==='turn.start'&&!frame.params.threadId){
      const number=created.length+1,result={id:'new-operation-'+number,state:'starting',...(withThread?{threadId:'new-thread-'+number}:{})};
      created.push({params:frame.params,result});w.calls.push({method:frame.method,params:frame.params});
      if(hold){hold=false;return new Promise(resolve=>{held=()=>resolve({kind:'result',result});});}
      return {kind:'result',result};
    }
    if(frame?.method==='applications.list'){
      const reply=await original(...args);reply.result.sessions.push(...indexed);return reply;
    }
    if(frame?.method==='message.queue'&&frame.params.operationId.startsWith('new-operation')){
      w.calls.push({method:frame.method,params:frame.params});return {kind:'result',result:{id:'accepted-queue',revision:1,state:'queued'}};
    }
    return original(...args);
  };
  w.createNew=async()=>{const create=descendants(w.el('workshop-projects'),'workshop-project-new')[0];await create.events.click({preventDefault(){},stopPropagation(){}});};
  return {...w,created,index:(rows)=>{indexed=rows;},holdNext(){hold=true;},release(){held();}};
}

test('an accepted new session immediately appears in active sessions while the server catalog is stale', async () => {
  const w=await newCatalogFixture();await w.createNew();w.el('workshop-tab-active').events.click();
  await w.send('立即可见的新任务');
  let rows=descendants(w.el('workshop-projects'),'workshop-session');
  assert.equal(rows.length,1);assert.match(text(rows[0]),/立即可见的新任务.*正在启动/);
  assert.equal(rows[0].attributes['aria-current'],'true');
  await w.el('workshop-refresh').events.click();await tick();
  rows=descendants(w.el('workshop-projects'),'workshop-session');
  assert.equal(rows.length,1,'A stale server page cannot erase the accepted session');
  assert.equal(w.el('workshop-title').textContent,'立即可见的新任务');
  w.index([{id:'new-thread-1',applicationId:'app',title:'后台确认的新任务',operationId:'new-operation-1',state:'running',lastSentAt:Math.floor(Date.now()/1000),updatedAt:Math.floor(Date.now()/1000)}]);
  await w.el('workshop-refresh').events.click();await tick();
  rows=descendants(w.el('workshop-projects'),'workshop-session');
  assert.equal(rows.length,1);assert.match(text(rows[0]),/后台确认的新任务/);
  assert.equal(w.el('workshop-title').textContent,'后台确认的新任务');
});

test('accepted sessions without a native thread can be reopened and multiple new sessions stay separate', async () => {
  const w=await newCatalogFixture(false);await w.createNew();w.el('workshop-tab-active').events.click();await w.send('第一条新任务');
  await w.createNew();await w.send('第二条新任务');
  assert.equal(w.created.length,2);
  const rows=descendants(w.el('workshop-projects'),'workshop-session');assert.equal(rows.length,2);
  await rows.find(row=>text(row).includes('第一条新任务')).events.click();
  assert.equal(w.el('workshop-title').textContent,'第一条新任务');
  assert.equal(w.calls.filter(call=>call.method==='history.read'&&call.params.threadId.startsWith('operation:')).length,0);
  await w.send('追加到第一条');
  assert.equal(w.calls.find(call=>call.method==='message.queue').params.operationId,'new-operation-1');
  const source=w.sources.findLast(item=>item.url.includes('new-operation-1'));
  source.emit({cursor:1,events:[],operation:{id:'new-operation-1',threadId:'native-thread',state:'starting'},approvals:[],artifacts:[],followups:[]});
  assert.equal(descendants(w.el('workshop-projects'),'workshop-session').length,2,'Binding a native thread replaces the provisional row');
});

test('the catalog binds a pending new session even when the computer clock is behind and no event has supplied its thread ID', async () => {
  const w=await newCatalogFixture(false);await w.createNew();w.el('workshop-tab-active').events.click();await w.send('等待原生会话');
  const computerNow=Math.floor(Date.now()/1000)-60;
  w.index([{id:'native-thread',applicationId:'app',title:'原生会话已确认',operationId:'new-operation-1',state:'running',lastSentAt:computerNow,updatedAt:computerNow}]);
  await w.el('workshop-refresh').events.click();await tick();
  const rows=descendants(w.el('workshop-projects'),'workshop-session');assert.equal(rows.length,1);
  await rows[0].events.click();
  assert.equal(w.el('workshop-title').textContent,'原生会话已确认');
  assert.ok(w.calls.some(call=>call.method==='history.read'&&call.params.threadId==='native-thread'));
});

test('accepting a new session after navigating elsewhere updates the sidebar without changing the selected conversation', async () => {
  const w=await newCatalogFixture();await w.createNew();w.holdNext();await w.send('后台接受的新任务');
  await descendants(w.el('workshop-projects'),'workshop-session')[0].events.click();
  w.release();await tick();await tick();
  assert.equal(w.el('workshop-title').textContent,'修复菜单');
  w.el('workshop-tab-active').events.click();
  assert.match(text(w.el('workshop-projects')),/后台接受的新任务/);
});

test('an unconfirmed send does not create an accepted active-session row', async () => {
  const w=await workshop();
  await descendants(w.el('workshop-projects'),'workshop-project-new')[0].events.click({preventDefault(){},stopPropagation(){}});
  w.el('workshop-tab-active').events.click();w.failNextSend();await w.send('结果未确认的新消息');
  assert.equal(descendants(w.el('workshop-projects'),'workshop-session').length,0);
  assert.equal(w.el('workshop-message').value,'');
  assert.match(text(w.el('workshop-transcript')),/结果未确认的新消息.*重试/);
  assert.equal(w.el('workshop-retry').hidden,false);
});

test('late title and prediction updates apply without advancing the transcript cursor or starting another turn', async () => {
  const w=await workshop();await w.send('修复标题');
  const source=w.sources.at(-1),page=w.page(10,[],'completed');
  page.operation={...page.operation,turnId:'turn-1',title:'修复菜单',predictionPending:true};
  source.emit(page);await tick();
  assert.equal(w.el('workshop-message').placeholder,'描述你的任务…');
  page.operation={...page.operation,title:'完善会话标题与建议',predictionPending:false,prediction:{sourceTurnId:'turn-1',text:'运行测试'}};
  source.emit(page);
  assert.equal(w.el('workshop-title').textContent,'完善会话标题与建议');
  assert.match(text(w.el('workshop-projects')),/完善会话标题与建议/);
  assert.equal(w.el('workshop-message').placeholder,'运行测试  · Tab 接受');
  assert.equal(w.el('workshop-message').value,'','The suggestion is not draft content before acceptance');
  const calls=w.calls.length;
  let prevented=false;w.el('workshop-message').focus();
  w.el('workshop-message').events.keydown({key:'Tab',preventDefault(){prevented=true;}});
  assert.equal(prevented,true);
  assert.equal(w.calls.length,calls,'Using a suggestion must not submit a turn');
  assert.equal(w.el('workshop-message').value,'运行测试');
  assert.equal(w.el('workshop-message').focused,true);
  assert.equal(w.el('workshop-message').placeholder,'描述你的任务…');
  assert.equal(w.el('workshop-message').selectionStart,'运行测试'.length);
  assert.equal(w.el('workshop-message').selectionEnd,'运行测试'.length);
  source.emit({...page,cursor:9,operation:{...page.operation,title:'过期标题'}});
  assert.equal(w.el('workshop-title').textContent,'完善会话标题与建议');
  assert.equal(w.el('workshop-message').value,'运行测试');
});

test('predictions respect the completed turn, existing drafts, attachments and selected conversation', async () => {
  const w=await workshop();await w.send('修改');
  const source=w.sources.at(-1),page=w.page(10,[],'completed');
  page.operation={...page.operation,turnId:'turn-2',prediction:{sourceTurnId:'turn-1',text:'旧建议'}};
  source.emit(page);await tick();
  assert.equal(w.el('workshop-message').placeholder,'描述你的任务…','A prediction from a previous turn is discarded');
  page.operation.prediction={sourceTurnId:'turn-2',text:'检查改动'};
  w.el('workshop-message').value='正在写的草稿';w.el('workshop-message').events.input();source.emit(page);
  let prevented=false;
  w.el('workshop-message').events.keydown({key:'Tab',preventDefault(){prevented=true;}});
  assert.equal(prevented,false,'Tab navigation remains native while a draft exists');
  assert.equal(w.el('workshop-message').value,'正在写的草稿');
  assert.equal(w.el('workshop-message').placeholder,'描述你的任务…');
  w.el('workshop-message').value='';w.el('workshop-message').events.input();
  assert.equal(w.el('workshop-message').placeholder,'检查改动  · Tab 接受');
  w.el('workshop-files').files=[{type:'image/png',size:10,name:'example.png'}];
  w.el('workshop-files').events.change({target:w.el('workshop-files')});
  await until(() => w.el('workshop-attachments').children.length === 1);
  assert.equal(w.el('workshop-message').placeholder,'描述你的任务…','An image draft also suppresses suggestions');
  await w.el('workshop-attachments').children[0].children[1].events.click();
  assert.equal(w.el('workshop-message').placeholder,'检查改动  · Tab 接受');
  source.emit({...page,operation:{...page.operation,state:'running'}});
  assert.equal(w.el('workshop-message').placeholder,'描述你的任务…');
  source.emit(page);
  await descendants(w.el('workshop-projects'),'workshop-project-new')[0].events.click({preventDefault(){},stopPropagation(){}});
  assert.equal(w.el('workshop-message').placeholder,'描述你的任务…','A new conversation must not inherit the previous suggestion');
  await descendants(w.el('workshop-projects'),'workshop-session')[0].events.click();
  assert.equal(w.el('workshop-message').placeholder,'检查改动  · Tab 接受');
});

test('only unmodified Tab accepts an inline suggestion outside IME composition and editable fields', async () => {
  const w=await workshop();await w.send('修改');
  const source=w.sources.at(-1),page=w.page(10,[],'completed');
  page.operation={...page.operation,turnId:'turn-1',prediction:{sourceTurnId:'turn-1',text:'检查结果'}};
  source.emit(page);await tick();
  const input=w.el('workshop-message');
  for(const flags of [{shiftKey:true},{ctrlKey:true},{metaKey:true},{altKey:true},{isComposing:true},{keyCode:229}]) {
    let prevented=false;
    input.events.keydown({key:'Tab',...flags,preventDefault(){prevented=true;}});
    assert.equal(prevented,false);assert.equal(input.value,'');
  }
  for(const field of ['readOnly','disabled']) {
    input[field]=true;let prevented=false;
    input.events.keydown({key:'Tab',preventDefault(){prevented=true;}});
    assert.equal(prevented,false);assert.equal(input.value,'');input[field]=false;
  }
  source.emit({...page,operation:{...page.operation,prediction:null}});
  let prevented=false;input.events.keydown({key:'Tab',preventDefault(){prevented=true;}});
  assert.equal(prevented,false,'Without a suggestion Tab keeps its normal focus behavior');
});

test('catalog refresh synchronizes titles of cached conversations and keeps unrelated drafts', async () => {
  const w=await workshop(),original=w.context.api;
  w.context.api=async (...args)=>{
    const reply=await original(...args);
    if(args[2]?.method==='applications.list')reply.result.sessions[0].title='新生成的标题';
    return reply;
  };
  w.el('workshop-message').value='保留草稿';w.el('workshop-message').events.input();
  await w.el('workshop-refresh').events.click();await tick();
  assert.equal(w.el('workshop-title').textContent,'新生成的标题');
  assert.match(text(w.el('workshop-projects')),/新生成的标题/);
  assert.equal(w.el('workshop-message').value,'保留草稿');
  await descendants(w.el('workshop-projects'),'workshop-project-new')[0].events.click({preventDefault(){},stopPropagation(){}});
  await descendants(w.el('workshop-projects'),'workshop-session')[0].events.click();
  assert.equal(w.el('workshop-title').textContent,'新生成的标题');
  assert.equal(w.el('workshop-message').value,'保留草稿');
});

test('Chrome notifications receive completion and questions while hidden, deduplicate retries and acknowledge delivery', async () => {
  const w = await workshop(undefined, [], new Map(), {notificationPermission:'granted'});
  const source = w.sources.find(source => source.url === '/notifications/PC');
  assert.ok(source);
  w.context.document.hidden = true; w.documentEvents.visibilitychange();
  assert.equal(source.closed, undefined, 'Background notification stream must remain open');
  const notice = {state:'completed',finishedAt:Date.now(),projectName:'项目',sessionName:'会话',summary:'已经完成',questionId:'',threadId:'thread-1'};
  source.emit({operationId:'operation-1',notice}); await tick();
  source.emit({operationId:'operation-1',notice}); await tick();
  source.emit({operationId:'operation-1',notice:{...notice,state:'input_required',questionId:'question-1',summary:'请选择方案'}}); await tick();
  assert.equal(w.notifications.length,2);
  assert.match(w.notifications[0].title,/已完成/);
  assert.equal(w.notifications[1].title,'工坊需要补充信息');
  assert.match(w.notifications[1].options.body,/请选择方案/);
  assert.notEqual(w.notifications[0].options.tag,w.notifications[1].options.tag);
  assert.equal(w.calls.filter(call => call.method === 'notifications.acknowledge').length,3);
  source.emit({operationId:'expired',notice:{...notice,finishedAt:Date.now()-901000}}); await tick();
  assert.equal(w.notifications.length,2);
  w.context.window.hakoWorkshop.reset();
  assert.equal(source.closed,true);
});

test('Chrome notification permission can be granted on sending and denial never registers iOS push', async () => {
  const granted = await workshop(undefined, [], new Map(), {notificationPermission:'default',grantNotifications:true});
  assert.ok(!granted.sources.some(source => source.url.startsWith('/notifications/')));
  await granted.send('开始任务');
  assert.ok(granted.sources.some(source => source.url === '/notifications/PC'));
  const denied = await workshop(undefined, [], new Map(), {notificationPermission:'default'});
  await denied.send('开始任务');
  assert.equal(denied.el('workshop-notifications').textContent,'Chrome 通知被阻止');
  assert.ok(!denied.sources.some(source => source.url.startsWith('/notifications/')));
  assert.ok(!denied.calls.some(call => call.method === 'notifications.register'));
});

test('authorization failure closes streams and prevents periodic and visibility retries until manual refresh', async () => {
  const w = await workshop(undefined, [], new Map(), {notificationPermission:'granted'});
  await w.send('运行');
  const client = w.context.window.hakoWorkshopConnection, connect = client.connect;
  let attempts = 0;
  client.connect = () => { attempts++; return connect(); };
  client.close = () => { client.authFailure = null; };
  const count = w.sources.length, timers = w.timers.length;
  assert.ok(count >= 2);
  client.authFailure = new Error('工坊认证失败（HTTP 403）');
  client.onAuthFailure('PC', client.authFailure);
  assert.ok(w.sources.every(source => source.closed));
  for (const source of w.sources) source.onerror();
  for (const interval of w.intervals) interval.callback();
  w.documentEvents.visibilitychange();
  await tick();
  assert.equal(w.sources.length, count);
  assert.equal(w.timers.length, timers);
  assert.equal(attempts, 0);
  assert.match(w.el('workshop-catalog-status').textContent, /403.*停止自动重连/);
  await w.el('workshop-refresh').events.click();
  assert.equal(attempts, 1);
  assert.equal(w.sources.filter(source => source.url === '/notifications/PC').length, 2);
  assert.equal(w.calls.filter(call => call.method === 'turn.start').length, 1);
});

test('Chrome notification stream reconnects after interruption without resending messages', async () => {
  const w = await workshop(undefined, [], new Map(), {notificationPermission:'granted'});
  const source = w.sources.find(source => source.url === '/notifications/PC');
  source.onerror(); assert.equal(source.closed,true);
  await w.timers.at(-1)(); await tick();
  assert.equal(w.sources.filter(source => source.url === '/notifications/PC').length,2);
  assert.ok(!w.calls.some(call => call.method === 'turn.start'));
});

test('failed Chrome notification creation remains unacknowledged until a later successful retry', async () => {
  const w = await workshop(undefined, [], new Map(), {notificationPermission:'granted'});
  const source = w.sources.find(source => source.url === '/notifications/PC');
  const NativeNotification = w.context.window.Notification;
  w.context.window.Notification = class extends NativeNotification { constructor() { throw new Error('系统通知暂不可用'); } };
  const notice = {state:'input_required',finishedAt:Date.now(),summary:'需要回答',questionId:'question',threadId:'thread-1'};
  source.emit({operationId:'operation-1',notice}); await tick();
  assert.equal(w.notifications.length,0);
  assert.ok(!w.calls.some(call => call.method === 'notifications.acknowledge'));
  w.context.window.Notification = NativeNotification;
  source.emit({operationId:'operation-1',notice}); await tick();
  assert.equal(w.notifications.length,1);
  assert.equal(w.calls.filter(call => call.method === 'notifications.acknowledge').length,1);
});

test('Chrome notifications default to enabled and the global switch persists across sessions and reloads', async () => {
  const storage = new Map(), w = await workshop(undefined, [], storage, {notificationPermission:'granted'});
  assert.equal(w.el('workshop-notifications-enabled').checked,true);
  const source = w.sources.find(source => source.url === '/notifications/PC');
  w.el('workshop-notifications-enabled').checked=false;
  w.el('workshop-notifications-enabled').events.change(); await tick();
  assert.equal(source.closed,true);
  assert.equal(storage.get('hako.workshop.notifications.enabled'),'false');
  const reopened = await workshop(undefined, [], storage, {notificationPermission:'granted'});
  assert.equal(reopened.el('workshop-notifications-enabled').checked,false);
  assert.ok(!reopened.sources.some(source => source.url.startsWith('/notifications/')));
  await reopened.send('关闭提醒后仍可发送');
  assert.ok(!reopened.calls.some(call => call.method === 'notifications.register'));
  reopened.el('workshop-notifications-enabled').checked=true;
  reopened.el('workshop-notifications-enabled').events.change(); await tick();
  assert.ok(reopened.sources.some(source => source.url === '/notifications/PC'));
});

test('Chrome notification controls are inside global settings and absent from the conversation toolbar', () => {
  const html=readFileSync(new URL('../internal/server/web/index.html',`file://${__filename}`),'utf8');
  assert.ok(!html.slice(html.indexOf('class="workshop-conversation-head"'),html.indexOf('id="workshop-transcript"')).includes('id="workshop-notifications"'));
  const settings=html.slice(html.indexOf('id="workshop-config-defaults-panel"'),html.indexOf('id="workshop-connection-editor"'));
  assert.match(settings,/id="workshop-notifications-enabled" type="checkbox" checked/);
  assert.match(settings,/id="workshop-notifications"/);
});
