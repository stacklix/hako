const assert = require('node:assert/strict');
const {test} = require('node:test');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');

async function openPage(pathname, investmentData) {
  const elements = new Map(), calls = [], timers = [];
  let ready;
  class TestNode {
    constructor() { this.hidden = false; this.value = ''; this.attributes = {}; this.children = []; this.dataset = {}; this.events = {}; this.contentWindow = {location:{replace() {}}}; }
    addEventListener(name, callback) { this.events[name] = callback; }
    setAttribute(name, value) { this.attributes[name] = value; }
    getAttribute(name) { return this.attributes[name]; }
    querySelectorAll() { return []; }
    removeAttribute(name) { delete this.attributes[name]; }
    focus() {}
    append(...children) { this.children.push(...children); }
    replaceChildren(...children) { this.children = children; }
    get firstChild() { return this.children[0]; }
    showModal() { this.open = true; }
    close() { this.open = false; }
  }
  function element() { return new TestNode(); }
  const document = {
    hidden: false,
    body: {classList: {toggle() {}}},
    getElementById(id) {
      if (!elements.has(id)) elements.set(id, element());
      return elements.get(id);
    },
    createElement: element,
    createElementNS(namespaceURI) { return Object.assign(element(), {namespaceURI}); },
    createTextNode(text) { const result = element(); result.textContent = text; return result; },
    querySelectorAll() { return [...elements.entries()].filter(([id, el]) => id.startsWith('nav-') && el.attributes['aria-current']).map(([, el]) => el); },
    addEventListener(event, callback) { if (event === 'DOMContentLoaded') ready = callback; }
  };
  const location = new URL(pathname, 'https://sora.test');
  const context = vm.createContext({document, window: {location, addEventListener() {}, scrollTo() {},
    history: {pushState(state, title, path) { location.href = new URL(path, location).href; }}},
    AbortSignal, URL, URLSearchParams, queueMicrotask, Node: TestNode, clearTimeout() {}, clearInterval() {},
    setInterval(callback) { timers.push(callback); },
    fetch: async (url, options) => {
      calls.push(url);
      if (url.startsWith('/consilium/api/investment/') && investmentData) {
        return {ok: true, json: async () => investmentData};
      }
      if (/\/system\/databases\/[^/]+\/query$/.test(url)) {
        const request = JSON.parse(options.body);
        assert.equal(options.headers['X-CSRF-Token'], 'test');
        const rows = request.offset ? [['2', null]] : [['1', '<script>unsafe</script>']];
        return {ok: true, json: async () => ({columns: ['id', 'name'], rows, offset: request.offset, limit: request.limit, hasMore: request.offset === 0})};
      }
      const responses = {
        '/consilium/api/system/databases': {databases: [
          {id: 'main', name: '服务端主库', file: 'hako.db', status: 'available', expectedVersion: 2, schema: {
            version: 2, tables: [{name: 'state', sql: 'CREATE TABLE state(id INTEGER PRIMARY KEY)', columns: [{name:'id', type:'INTEGER', notNull:false, default:null, primaryKey:1, hidden:0}]}]
          }},
          {id:'notifications', name: '通知网关', file: 'notifications.sqlite', status: 'disabled', expectedVersion: 2},
          {id:'ledger', name: '个人账本', file: 'ledger.sqlite', status: 'available', expectedVersion: 3, schema: {
            version: 3, tables: [{name: 'investment_accounts', sql: 'CREATE TABLE investment_accounts(id TEXT PRIMARY KEY)'}]
          }}
        ]},
        '/consilium/api/session': {csrfToken: 'test', username: 'Admin'},
        '/consilium/api/agents': {agents: [], updatedAt: '2026-10-30T12:00:00Z'},
        '/consilium/api/applications': {applications: []}
      };
      assert.ok(url in responses, `unexpected request: ${url}`);
      return {ok: true, json: async () => responses[url]};
    }
  });
  for (const file of ['app.js', 'device-files.js', 'system-data.js', 'applications.js', 'investment.js']) {
    vm.runInContext(readFileSync(new URL(`../internal/server/web/${file}`, `file://${__filename}`), 'utf8'), context);
  }
  await ready();
  await new Promise(setImmediate);
  return {document, calls, timers, context};
}

test('workshop session 401 stops the old session once and allows QR sign-in again', async () => {
  const {context, document} = await openPage('/consilium/workshop');
  const get = id => document.getElementById(id);
  let resets = 0, starts = 0, codes = 0, poll;
  context.window.hakoWorkshop = {reset() { resets++; }, start() { starts++; }, setVisible() {}};
  context.setTimeout = callback => { poll = callback; };
  const replies = [];
  context.fetch = async url => {
    if (url === '/consilium/api/session') return new Promise(resolve => replies.push(resolve));
    if (url === '/consilium/api/login/requests') {
      codes++;
      return {ok:true, json:async () => ({id:'qr', expiresAt:new Date(Date.now()+60000).toISOString()})};
    }
    if (url === '/consilium/api/login/requests/qr') return {ok:true, json:async () => ({status:'approved'})};
    assert.equal(url, '/consilium/api/login/requests/qr/complete');
    return {ok:true, json:async () => ({csrfToken:'new', username:'Admin'})};
  };
  const requests = Array.from({length:3}, () => assert.rejects(context.api('session'), {cause:'admin_login_required'}));
  const expired = {ok:false, status:401, json:async () => ({error:'admin_login_required'})};
  replies[0](expired);
  await requests[0];
  replies[1](expired);
  await requests[1];
  assert.equal(vm.runInContext('csrf', context), '');
  assert.equal(get('dashboard').hidden, true);
  assert.equal(get('landing-grid').hidden, false);
  assert.equal(get('login-qr').src, '/consilium/api/login/requests/qr/qr');
  await poll();
  replies[2](expired);
  await requests[2];
  assert.equal(vm.runInContext('csrf', context), 'new');
  assert.equal(get('dashboard').hidden, false);
  assert.deepEqual([resets, codes, starts], [1, 1, 1]);
});

test('application dialogs resolve only after explicit confirmation and serialize requests', async () => {
  const {document, context} = await openPage('/consilium/agents');
  const get = id => document.getElementById(id), dialogs = context.window.hakoDialogs;
  const first = dialogs.confirm('<b>Remove device?</b>', {title:'Remove device', danger:true});
  const second = dialogs.prompt('Edit message', {value:'original\nmessage', inputLabel:'Message'});
  assert.equal(get('app-dialog').open, true);
  assert.equal(get('app-dialog-message').textContent, '<b>Remove device?</b>');
  get('app-dialog-cancel').events.click();
  assert.equal(await first, false);
  assert.equal(get('app-dialog-input').value, 'original\nmessage');
  get('app-dialog-input').value = 'edited\nmessage';
  get('app-dialog-form').events.submit({preventDefault() {}});
  assert.equal(await second, 'edited\nmessage');
  assert.equal(get('app-dialog').open, false);
  assert.equal(get('app-dialog-input').value, '');
  const accepted = dialogs.confirm('Continue?');
  get('app-dialog-form').events.submit({preventDefault() {}});
  assert.equal(await accepted, true);
});

test('navigation and logout cancel active and queued application dialogs', async () => {
  const {document, context} = await openPage('/consilium/agents');
  const dialogs = context.window.hakoDialogs;
  const pending = dialogs.confirm('Remove device?'), queued = dialogs.prompt('Edit message');
  context.window.hakoNavigation.navigate('/consilium/applications');
  assert.equal(await pending, false);
  assert.equal(await queued, null);
  const pendingLogout = dialogs.confirm('Disable application?');
  vm.runInContext('loggedIn(false)', context);
  assert.equal(await pendingLogout, false);
  assert.equal(document.getElementById('app-dialog').open, false);
});

for (const [path, page, title] of [
  ['/consilium/', 'agents', '设备管理 · 总览'],
  ['/consilium/agents', 'agents', '设备管理 · 总览'],
  ['/consilium/agents/overview', 'agents', '设备管理 · 总览'],
  ['/consilium/agents/terminal', 'agents', '设备管理 · 终端'],
  ['/consilium/agents/files', 'agents', '设备管理 · 文件管理'],
  ['/consilium/applications', 'applications', '应用管理']
]) {
  test(`${path} opens only its page and refreshes only its data`, async () => {
    const {document, calls, timers, context} = await openPage(path);
    const get = id => document.getElementById(id);
    assert.equal(get('dashboard').hidden, false);
    const terminal = path.endsWith('/terminal');
    const files = path.endsWith('/files');
    assert.equal(get('files-page').hidden, !files);
    assert.equal(get('agents-page').hidden, page !== 'agents' || terminal || files);
    assert.equal(get('terminal-page').hidden, !terminal);
    assert.equal(get('applications-page').hidden, page !== 'applications');
    assert.equal(get(`nav-${page}`).attributes['aria-current'], page === 'agents' ? 'true' : 'page');
    assert.equal(get('agents-subnav').hidden, false);
    assert.equal(get('nav-agents').attributes['aria-current'], 'true');
    if (page === 'agents') {
      assert.equal(get('agents-subnav').hidden, false);
      assert.equal(get('nav-agents-' + (terminal ? 'terminal' : files ? 'files' : 'overview')).attributes['aria-current'], 'page');
    }
    assert.equal(get('page-title').textContent, title);
    assert.equal(document.title, `${title} · Sora 管理控制台`);
    const endpoint = page === 'agents' ? '/consilium/api/agents' : '/consilium/api/applications';
    assert.deepEqual(calls, ['/consilium/api/session', endpoint]);
    timers.forEach(callback => callback());
    await new Promise(setImmediate);
    if (page === 'applications') {
      assert.deepEqual(calls, ['/consilium/api/session', endpoint], 'application credentials are refreshed on demand');
      await context.refreshApplications();
    }
    assert.deepEqual(calls, ['/consilium/api/session', endpoint, endpoint]);
    context.loggedIn(false);
    assert.equal(get('dashboard').hidden, true);
    assert.equal(get('login-panel').hidden, false);
    timers.forEach(callback => callback());
    await new Promise(setImmediate);
    assert.equal(calls.length, 3, 'logout stops page polling');
  });
}

test('notification gateway opens the requested second-level menu after Hako login', async () => {
  const {document, calls, context} = await openPage('/consilium/notifications/webhooks');
  const get = id => document.getElementById(id);
  assert.equal(get('notification-subnav').hidden, false);
  assert.equal(get('notifications-page').hidden, false);
  assert.equal(get('nav-notifications-webhooks').attributes['aria-current'], 'page');
  assert.equal(get('notifications-frame').dataset.route, '/consilium/notifications-ui/?view=webhooks');
  assert.deepEqual(calls, ['/consilium/api/session']);
  context.loggedIn(false);
  assert.equal(get('notifications-frame').dataset.route, 'about:blank');
});

test('parent navigation toggles second-level menus without navigating or fetching', async () => {
  const {document, calls, context} = await openPage('/consilium/agents/terminal');
  const before = [...calls], href = context.window.location.href;
  for (const [page, panel] of Object.entries({agents:'agents-subnav',notifications:'notification-subnav',investment:'investment-subnav',system:'system-subnav'})) {
    const button=document.getElementById('nav-'+page), submenu=document.getElementById(panel);
    const expanded=button.attributes['aria-expanded']==='true';
    button.events.click();
    assert.equal(submenu.hidden, expanded);
    assert.equal(button.attributes['aria-expanded'], String(!expanded));
    button.events.click();
    assert.equal(submenu.hidden, !expanded);
    assert.equal(context.window.location.href, href);
  }
  assert.deepEqual(calls, before);
  assert.equal(document.getElementById('terminal-page').hidden, false);
});

test('SPA navigation switches page data and clears old menu selection without resetting terminals', async () => {
  const {document, calls, context} = await openPage('/consilium/agents/overview');
  let resets = 0;
  context.window.hakoTerminal = {reset() { resets++; }, setVisible() {}};
  const navigate = path => context.window.hakoNavigation.navigate(path);
  assert.equal(navigate('/consilium/applications'), true);
  await new Promise(setImmediate);
  assert.equal(context.window.location.pathname, '/consilium/applications');
  assert.equal(document.getElementById('agents-page').hidden, true);
  assert.equal(document.getElementById('nav-agents-overview').attributes['aria-current'], undefined);
  assert.equal(document.getElementById('nav-applications').attributes['aria-current'], 'page');
  assert.equal(document.getElementById('agents-subnav').hidden, false);
  assert.equal(document.getElementById('nav-agents').attributes['aria-current'], 'true');
  assert.equal(navigate('/consilium/notifications/messages?channel=apns'), true);
  assert.equal(document.getElementById('notifications-frame').dataset.route, '/consilium/notifications-ui/?view=messages&channel=apns');
  assert.equal(navigate('/consilium/agents/overview'), true);
  await new Promise(setImmediate);
  assert.equal(document.getElementById('notifications-frame').dataset.route, 'about:blank');
  assert.equal(calls.filter(url => url.endsWith('/session')).length, 1);
  assert.equal(resets, 0);
  assert.equal(navigate('/consilium/api/agents'), false);
  assert.equal(navigate('/consilium/investment/watchlist'), false);
  assert.equal(navigate('https://other.test/consilium/agents'), false);
  context.loggedIn(false);
  assert.equal(resets, 1);
});

test('late application data cannot reappear after logout on another SPA page', async () => {
  const {document, context} = await openPage('/consilium/agents');
  let finish;
  const nativeFetch = context.fetch;
  context.fetch = (url, options) => url.endsWith('/applications') ? new Promise(resolve => { finish = resolve; }) : nativeFetch(url, options);
  context.window.hakoNavigation.navigate('/consilium/applications');
  context.window.hakoNavigation.navigate('/consilium/agents/overview');
  context.loggedIn(false);
  finish({ok:true, json:async () => ({applications:[{id:'late',name:'late session'}]})});
  await new Promise(setImmediate);
  assert.equal(document.getElementById('application-list').children.length, 0);
});

const investmentData = {tables: {
  investment_accounts: [{id: 'bank', name: '测试银行', account_type: 'deposits', currency: 'CNY', sort_order: '0'}],
  investment_assets: [
    {id: 'deposit', name: '测试存单', asset_type: 'certificate', quote_currency: 'CNY'},
    {id: 'watch', name: '测试股票', symbol: '600519', asset_type: 'stock', instrument_id: 'stock', quote_currency: 'CNY'}
  ],
  investment_events: [{id: '1', account_id: 'bank', asset_id: 'deposit', event_type: 'income',
    effective_date: '2026-11-09', sequence: '0', amount: '20', settled_amount: '400'}],
  investment_daily_snapshots: [
    {snapshot_date: '2026-10-31', total_cny: '950', cumulative_gain_cny: '50', status: 'complete'},
    {snapshot_date: '2026-11-08', total_cny: '990', total_usd: '139', cumulative_gain_cny: '90', status: 'complete'},
    {snapshot_date: '2026-11-09', total_cny: '1000', total_usd: '140', cumulative_gain_cny: '100', daily_gain_cny: '10', status: 'complete'}
  ],
  investment_account_daily_snapshots: [{account_id: 'bank', snapshot_date: '2026-11-09', status: 'complete', cash_native: '600', holdings_native: '400', gain_native: '100'}],
  market_daily_prices: [
    {instrument_id: 'stock', session_date: '2026-11-02', price: '50', is_final: '1', source: '测试行情'},
    {instrument_id: 'stock', session_date: '2026-11-09', price: '55', is_final: '1', source: '测试行情'}
  ],
  investment_balance_accounts: [{id: 'cash', category: 'cash', name: '现金钱包', currency: 'CNY', sort_order: '0'}],
  investment_balance_records: [{balance_account_id: 'cash', amount: '50', recorded_at: '2026-11-09T01:00:00Z'}],

}};

for (const [view, title, contents] of [
  ['overview', '总览', [/日终总览.*1,000\.00/, /资产变化曲线/, /盈亏日历/, /测试银行/]],
  ['accounts', '账户', [/测试银行.*1,000\.00/, /测试存单/, /支取利息.*20\.00.*400\.00/]],
  ['balance-sheet', '资产负债', [/总资产.*1,050\.00/, /较上月底.*\+[^\d]*100\.00/, /资产构成/, /资产趋势.*净资产趋势/, /资产月历.*11 月.*1,050\.00/,
    /现金钱包/, /2026-10-31.*950\.00/]]
]) {
  test(`investment ${view} displays saved values under its read-only menu`, async () => {
    const path = view === 'overview' ? '/consilium/investment' : '/consilium/investment/' + view;
    const {document, calls, context} = await openPage(path, investmentData);
    const get = id => document.getElementById(id);
    const text = node => [node.textContent || '', ...node.children.map(text)].join(' ');
    assert.deepEqual(calls, ['/consilium/api/session', '/consilium/api/investment/' + view]);
    assert.equal(get('investment-subnav').hidden, false);
    assert.equal(get('investment-page').hidden, false);
    assert.equal(get('nav-investment-' + view).attributes['aria-current'], 'page');
    assert.equal(get('page-title').textContent, '投资记账 · ' + title);
    assert.match(get('investment-status').textContent, /只读/);
    for (const pattern of contents) assert.match(text(get('investment-content')), pattern);
    context.loggedIn(false);
    assert.equal(get('investment-content').children.length, 0);
  });
}

test('switching investment subpages rejects late results from the previous route', async () => {
  const {document, context} = await openPage('/consilium/agents', investmentData);
  let finish;
  const nativeFetch = context.fetch;
  context.fetch = (url, options) => url.endsWith('/investment/overview') ? new Promise(resolve => { finish = resolve; }) : nativeFetch(url, options);
  context.window.hakoNavigation.navigate('/consilium/investment/overview');
  context.window.hakoNavigation.navigate('/consilium/investment/accounts');
  await new Promise(setImmediate);
  const current = document.getElementById('investment-content').children[0];
  finish({ok:true, json:async () => ({tables:{}})});
  await new Promise(setImmediate);
  assert.equal(document.getElementById('investment-content').children[0], current);
  assert.equal(document.getElementById('page-title').textContent, '投资记账 · 账户');
  context.window.hakoNavigation.navigate('/consilium/applications');
  context.loggedIn(false);
  assert.equal(document.getElementById('investment-content').children.length, 0);
});

test('investment pages keep the latest complete snapshot while a newer day is pending', async () => {
  const data = structuredClone(investmentData);
  data.tables.investment_daily_snapshots.push({snapshot_date: '2026-11-10', status: 'missing'});
  data.tables.investment_account_daily_snapshots.push(
    {account_id: 'bank', snapshot_date: '2026-11-10', status: 'partial', cash_native: '700'},
    {account_id: 'other', snapshot_date: '2026-11-11', status: 'complete', cash_native: '9000', holdings_native: '0', gain_native: '0'});
  const text = node => [node.textContent || '', ...node.children.map(text)].join(' ');
  for (const page of ['overview', 'accounts', 'balance-sheet']) {
    const {document} = await openPage('/consilium/investment/' + page, data);
    const content = text(document.getElementById('investment-content'));
    assert.match(content, page === 'balance-sheet' ? /总资产.*1,050\.00/ : /1,000\.00/);
    if (page !== 'balance-sheet') {
      assert.match(content, /日终快照 2026-11-09 · 已保存 · 2026-11-10 尚未完成/);
      assert.doesNotMatch(content, /9,000\.00/);
    }
  }
});

test('pending snapshots never become zero totals or overwrite a complete zero balance', async () => {
  const data = structuredClone(investmentData);
  data.tables.investment_daily_snapshots = [{snapshot_date: '2026-11-10', status: 'missing'}];
  data.tables.investment_account_daily_snapshots = [{account_id: 'bank', snapshot_date: '2026-11-10', status: 'partial', cash_native: '700'}];
  const text = node => [node.textContent || '', ...node.children.map(text)].join(' ');
  for (const page of ['overview', 'accounts']) {
    const {document} = await openPage('/consilium/investment/' + page, data);
    const content = text(document.getElementById('investment-content'));
    assert.match(content, /暂无完整的日终快照 · 2026-11-10 尚未完成/);
    assert.doesNotMatch(content, /账户总资产[^—]*700\.00|总资产 · CNY[^—]*0\.00/);
  }
  data.tables.investment_daily_snapshots.unshift({snapshot_date: '2026-11-09', status: 'complete', total_cny: '0', cumulative_gain_cny: '0'});
  data.tables.investment_account_daily_snapshots.unshift({account_id: 'bank', snapshot_date: '2026-11-09', status: 'complete', cash_native: '0', holdings_native: '0', gain_native: '0'});
  for (const page of ['overview', 'accounts']) {
    const {document} = await openPage('/consilium/investment/' + page, data);
    const content = text(document.getElementById('investment-content'));
    assert.match(content, /日终快照 2026-11-09 · 已保存/);
    assert.match(content, /0\.00/);
  }
});

test('balance charts align recorded balances to Beijing dates and leave missing valuation days open', async () => {
  const {context} = await openPage('/consilium/investment/balance-sheet', investmentData);
  const {points, monthEnds} = vm.runInContext(`investmentBalanceHistory(
    [{balance_account_id: 'cash', amount: '50', recorded_at: '2026-10-31T16:15:00Z'}],
    new Map([['cash', {category: 'cash'}]]),
    [{snapshot_date: '2026-11-01', total_cny: '1000'}, {snapshot_date: '2026-11-02', status: 'missing'}],
    [{snapshot_date: '2026-10-31', total_cny: '950'}], '1000', true)`, context);
  assert.equal(monthEnds[0].day, '2026-10-31');
  assert.equal(monthEnds[0].assets, '950');
  assert.equal(points.find(point => point.day === '2026-11-01').assets, '1050');
  assert.equal(monthEnds.at(-1).net, undefined);
  const deficit = vm.runInContext(`investmentBalanceTotals({cash: '50', fixed: '0', receivables: '0', liabilities: '10'}, '-80')`, context);
  assert.equal(deficit.assets, '50');
  assert.equal(deficit.liabilities, '90');
  assert.equal(deficit.net, '-40');
});

test('data management shows database tables, queries rows and switches to structure', async () => {
  const {document, calls, context} = await openPage('/consilium/system/data');
  assert.deepEqual(calls, ['/consilium/api/session', '/consilium/api/system/databases', '/consilium/api/system/databases/main/query']);
  assert.equal(document.getElementById('system-page').hidden, false);
  assert.equal(document.getElementById('nav-system').attributes['aria-current'], 'true');
  assert.equal(document.getElementById('page-title').textContent, '系统管理 · 数据管理');
  assert.equal(document.getElementById('system-subnav').hidden, false);
  assert.equal(document.getElementById('nav-system-data').attributes['aria-current'], 'page');
  const text = node => [node.textContent || '', ...node.children.map(text)].join(' ');
  const content = text(document.getElementById('system-databases'));
  assert.match(content, /服务端主库.*hako.db · 版本 2.*state/);
  assert.match(content, /个人账本.*ledger\.sqlite · 版本 3.*investment_accounts/);
  assert.match(content, /未启用/);
  assert.match(text(document.getElementById('data-results')), /<script>unsafe<\/script>/);
  document.getElementById('data-tab-schema').events.click();
  assert.equal(document.getElementById('data-schema-panel').hidden, false);
  assert.equal(document.getElementById('data-rows-panel').hidden, true);
  assert.match(text(document.getElementById('data-columns')), /id.*INTEGER/);
  assert.match(document.getElementById('data-ddl').textContent, /CREATE TABLE state/);
  document.getElementById('data-sql').value = 'SELECT edited';
  await document.getElementById('data-next').events.click();
  assert.match(document.getElementById('data-result-status').textContent, /101–101/);
  assert.match(text(document.getElementById('data-results')), /NULL/);
  await vm.runInContext('selectDataTable("ledger", "investment_accounts")', context);
  await new Promise(setImmediate);
  assert.match(document.getElementById('data-ddl').textContent, /investment_accounts/);
  assert.equal(calls.at(-1), '/consilium/api/system/databases/ledger/query');
  vm.runInContext('resetDatabaseManager()', context);
  assert.equal(document.getElementById('data-results').children.length, 0);
  assert.equal(document.getElementById('data-sql').value, '');
  assert.equal(document.getElementById('data-run').disabled, true);
});

test('database groups start collapsed and keep only one open across catalog renders', async () => {
  const {document, context} = await openPage('/consilium/system/data');
  const groups = () => document.getElementById('system-databases').children;
  const states = () => groups().map(group => group.open);
  const toggle = index => groups()[index].children[0].events.click({preventDefault() {}});
  assert.deepEqual(states(), [false, false, false]);
  toggle(0);
  assert.deepEqual(states(), [true, false, false]);
  toggle(2);
  assert.deepEqual(states(), [false, false, true]);
  vm.runInContext("selectDataTable('ledger', 'investment_accounts')", context);
  await new Promise(setImmediate);
  assert.deepEqual(states(), [false, false, true]);
  await document.getElementById('system-refresh').events.click();
  assert.deepEqual(states(), [false, false, true]);
  toggle(2);
  assert.deepEqual(states(), [false, false, false]);
  toggle(1);
  assert.deepEqual(states(), [false, true, false]);
  vm.runInContext('resetDatabaseManager()', context);
  await document.getElementById('system-refresh').events.click();
  assert.deepEqual(states(), [false, false, false]);
});

test('late database query responses cannot replace a new table or restore logged-out data', async () => {
  const {document, context} = await openPage('/consilium/system/data');
  let finish;
  const nativeFetch = context.fetch;
  context.fetch = (url, options) => url.includes('/main/query') ? new Promise(resolve => { finish = resolve; }) : nativeFetch(url, options);
  const old = vm.runInContext('executeDatabaseQuery()', context);
  assert.equal(typeof finish, 'function');
  vm.runInContext('selectDataTable("ledger", "investment_accounts")', context);
  await new Promise(setImmediate);
  const current = document.getElementById('data-results').children[0];
  finish({ok:true, json:async () => ({columns:['late'], rows:[['old database']],offset:0,limit:100,hasMore:false})});
  await old;
  assert.equal(document.getElementById('data-results').children[0], current);
  vm.runInContext('selectDataTable("main", "state")', context);
  const pending = finish;
  vm.runInContext('resetDatabaseManager()', context);
  pending({ok:true, json:async () => ({columns:['late'],rows:[['old session']],offset:0,limit:100,hasMore:false})});
  await new Promise(setImmediate);
  assert.equal(document.getElementById('data-results').children.length,0);
  assert.equal(document.getElementById('data-run').disabled,true);
});
