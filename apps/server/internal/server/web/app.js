'use strict';
const $ = id => document.getElementById(id);
window.hakoDialogs = (() => {
  const dialog = $('app-dialog'), queue = [];
  let active = null;
  const cancelled = request => ['prompt','password'].includes(request.kind) ? null : false;
  function next() {
    if (active || !queue.length) return;
    active = queue.shift();
    const {kind, message, options} = active;
    $('app-dialog-title').textContent = options.title || (kind === 'confirm' ? '确认操作' : kind === 'prompt' ? '编辑内容' : '提示');
    $('app-dialog-message').textContent = message;
    $('app-dialog-field').hidden = kind !== 'prompt';
    $('app-dialog-field-name').textContent = options.inputLabel || '内容';
    $('app-dialog-input').value = options.value || '';
    $('app-dialog-input').maxLength = options.maxLength || 4000;
    $('app-dialog-password-fields').hidden = kind !== 'password';
    $('app-dialog-password').value = '';
    $('app-dialog-password-confirm').value = '';
    $('app-dialog-password-confirm-field').hidden = !options.confirmPassword;
    $('app-dialog-password').required = kind === 'password';
    $('app-dialog-password-confirm').required = kind === 'password' && !!options.confirmPassword;
    $('app-dialog-error').hidden = true;
    $('app-dialog-cancel').hidden = kind === 'alert';
    $('app-dialog-submit').textContent = options.confirmLabel || (kind === 'prompt' ? '保存' : '确认');
    $('app-dialog-submit').className = options.danger ? 'app-dialog-danger' : 'primary';
    dialog.setAttribute('role', kind === 'alert' ? 'alertdialog' : 'dialog');
    dialog.showModal();
    if (kind === 'password') $('app-dialog-password').focus();
    else if (kind === 'prompt') $('app-dialog-input').focus();
    else (kind === 'alert' ? $('app-dialog-submit') : $('app-dialog-cancel')).focus();
  }
  function finish(value) {
    const request = active;
    if (!request) return;
    active = null;
    $('app-dialog-input').value = '';
    $('app-dialog-password').value = '';
    $('app-dialog-password-confirm').value = '';
    dialog.close();
    request.resolve(value);
    queueMicrotask(next);
  }
  function open(kind, message, options = {}) {
    return new Promise(resolve => { queue.push({kind, message, options, resolve}); next(); });
  }
  function cancelAll() {
    for (const request of queue.splice(0)) request.resolve(cancelled(request));
    if (active) finish(cancelled(active));
  }
  $('app-dialog-form').addEventListener('submit', event => {
    event.preventDefault();
    if (!active) return;
    if (active.kind === 'password') {
      const value = $('app-dialog-password').value;
      if (!value || value.length > 1024 || (active.options.confirmPassword && value !== $('app-dialog-password-confirm').value)) {
        $('app-dialog-error').textContent = !value ? '请输入备份密码。' : value.length > 1024 ? '密码最多 1024 个字符。' : '两次输入的密码不一致。';
        $('app-dialog-error').hidden = false;
        return;
      }
      finish(value);
    } else finish(active.kind === 'prompt' ? $('app-dialog-input').value : true);
  });
  $('app-dialog-cancel').addEventListener('click', () => { if (active) finish(cancelled(active)); });
  dialog.addEventListener('cancel', event => { event.preventDefault(); if (active) finish(cancelled(active)); });
  window.addEventListener('pagehide', cancelAll);
  return {confirm: (message, options) => open('confirm', message, options), alert: (message, options) => open('alert', message, options), prompt: (message, options) => open('prompt', message, options), password: (message, options) => open('password', message, options), cancelAll};
})();
let navigationCollapsed = false;
try { navigationCollapsed = localStorage.getItem('hako.navigation.collapsed.v1') === '1'; } catch {}
function setNavigationCollapsed(value) {
  navigationCollapsed = value; document.body.classList.toggle('nav-collapsed', value);
  for (const id of ['nav-expand', 'workshop-nav-expand', 'terminal-nav-expand']) { $(id).hidden = !value; $(id).setAttribute('aria-expanded', String(!value)); }
  $('nav-collapse').setAttribute('aria-expanded', String(!value));
  try { localStorage.setItem('hako.navigation.collapsed.v1', value ? '1' : '0'); } catch {}
}
$('nav-collapse').addEventListener('click', () => setNavigationCollapsed(true));
$('nav-expand').addEventListener('click', () => setNavigationCollapsed(false));
$('workshop-nav-expand').addEventListener('click', () => setNavigationCollapsed(false));
$('terminal-nav-expand').addEventListener('click', () => setNavigationCollapsed(false));
setNavigationCollapsed(navigationCollapsed);
const navigationGroups = {agents:'agents-subnav', notifications:'notification-subnav', investment:'investment-subnav', system:'system-subnav'};
function expandNavigationGroup(page, expanded) {
  if (expanded) for (const other of Object.keys(navigationGroups)) {
    if (other === page) continue;
    $(navigationGroups[other]).hidden = true;
    $('nav-' + other).setAttribute('aria-expanded', 'false');
  }
  $(navigationGroups[page]).hidden = !expanded;
  $('nav-' + page).setAttribute('aria-expanded', String(expanded));
}
for (const page of Object.keys(navigationGroups)) $('nav-' + page).addEventListener('click', () => {
  expandNavigationGroup(page, $('nav-' + page).getAttribute('aria-expanded') !== 'true');
});
const notificationPages = {overview:'工作台', channels:'通知渠道', messages:'消息中心', webhooks:'Webhooks'};
const investmentPages = {overview:'总览', accounts:'账户', 'balance-sheet':'资产负债'};
const adminPages = {
  '/consilium/workshop': {id: 'workshop', title: '代码工坊', description: '连接执行电脑，在项目中继续你的编程会话。'},
  '/consilium/agents': {id: 'agents', title: '设备管理 · 总览', description: '查看连接状态，管理文件，打开终端或调用设备能力。'},
  '/consilium/agents/files': {id: 'agents', view: 'files', title: '设备管理 · 文件管理', description: '浏览 Kage 的 Windows 用户目录，预览和编辑 256 KB 以内的文本文件。'},
  '/consilium/agents/terminal': {id: 'agents', view: 'terminal', title: '设备管理 · 终端', description: '打开 Kage 本机 PowerShell 或连接 SSH，切换页面后会话继续保持。'},
  '/consilium/applications': {id: 'applications', title: '应用管理', description: '管理第三方应用的登录方式、数据权限和密钥。'},
  '/consilium/system': {id: 'system', title: '系统管理 · 数据管理', description: '浏览数据库与表数据，执行 SQL 查询。'},
  '/consilium/system/data': {id: 'system', title: '系统管理 · 数据管理', description: '浏览数据库与表数据，执行 SQL 查询。'}
};
function resolveAdminRoute(pathname) {
  const notifications = /^\/consilium\/notifications(?:\/(overview|channels|bots|messages|webhooks|settings))?$/.exec(pathname);
  const investments = /^\/consilium\/investment(?:\/(overview|accounts|balance-sheet))?$/.exec(pathname);
  const page = adminPages[pathname] || (['/consilium/', '/consilium/agents/overview'].includes(pathname) ? adminPages['/consilium/agents'] : null);
  if (!notifications && !investments && !page) return null;
  const view = notifications?.[1] || 'overview';
  return {adminPage: page, currentPage: notifications ? 'notifications' : investments ? 'investment' : page.id,
    notificationPage: notifications ? (['bots', 'settings'].includes(view) ? 'channels' : view) : null,
    investmentPage: investments ? investments[1] || 'overview' : null};
}
let {adminPage, currentPage, notificationPage, investmentPage} = resolveAdminRoute(window.location.pathname);

function showNotificationFrame(visible) {
  const frame = $('notifications-frame');
  const replace = source => {
    if (frame.dataset.route === source) return;
    frame.dataset.route = source;
    // The shell owns browser history; iframe navigation must not add extra entries.
    frame.contentWindow.location.replace(source);
  };
  if (!visible || !notificationPage) {
    replace('about:blank');
    return;
  }
  const query = new URLSearchParams({view: notificationPage});
  const bot = new URLSearchParams(window.location.search).get('bot');
  if (bot) query.set('bot', bot);
  const channel = new URLSearchParams(window.location.search).get('channel');
  if (notificationPage === 'messages' && (channel === 'wechat' || channel === 'apns')) query.set('channel', channel);
  const source = '/consilium/notifications-ui/?' + query;
  replace(source);
}
function showPage() {
  const agents = currentPage === 'agents';
  const terminal = agents && adminPage.view === 'terminal';
  const files = agents && adminPage.view === 'files';
  $('agents-page').hidden = !agents || terminal || files;
  $('agent-actions').hidden = !agents || terminal || files;
  $('files-page').hidden = !files;
  if (files && agentListing) window.hakoFiles.updateAgents(agentListing.agents);
  $('application-actions').hidden = currentPage !== 'applications';
  $('terminal-page').hidden = !terminal;
  document.body.classList.toggle('is-terminal-management', terminal);
  window.hakoTerminal?.setVisible(terminal);
  $('workshop-page').hidden = currentPage !== 'workshop';
  window.hakoWorkshop?.setVisible(currentPage === 'workshop');
  $('applications-page').hidden = currentPage !== 'applications';
  $('system-page').hidden = currentPage !== 'system';
  document.body.classList.toggle('is-data-management', currentPage === 'system');
  $('notifications-page').hidden = !notificationPage;
  $('investment-page').hidden = !investmentPage;
  const navigationGroup = currentPage === 'applications' ? 'agents' : currentPage;
  if (navigationGroups[navigationGroup]) expandNavigationGroup(navigationGroup, true);
  for (const link of document.querySelectorAll('#main-navigation [aria-current]')) link.removeAttribute('aria-current');
  $('nav-' + currentPage).setAttribute('aria-current', navigationGroups[currentPage] ? 'true' : 'page');
  if (currentPage === 'applications') $('nav-agents').setAttribute('aria-current', 'true');
  if (agents) $('nav-agents-' + (adminPage.view || 'overview')).setAttribute('aria-current', 'page');
  if (notificationPage) $('nav-notifications-' + notificationPage).setAttribute('aria-current', 'page');
  if (investmentPage) $('nav-investment-' + investmentPage).setAttribute('aria-current', 'page');
  if (currentPage === 'system') $('nav-system-data').setAttribute('aria-current', 'page');
  $('page-title').textContent = notificationPage ? '通知网关 · ' + notificationPages[notificationPage] :
    investmentPage ? '投资记账 · ' + investmentPages[investmentPage] : adminPage.title;
  $('page-description').textContent = notificationPage ? '统一管理通知渠道、消息和 Webhooks。' :
    investmentPage ? '查看 iOS 已同步的投资账本。' : adminPage.description;
  document.title = $('page-title').textContent + ' · Sora 管理控制台';
}
function loadCurrentPage() {
  if (!csrf) return;
  showNotificationFrame(true);
  void refresh().catch(e => notice(e.message));
  void refreshApplications();
  void refreshDatabaseSchemas();
  if (investmentPage) void refreshInvestment();
  if (currentPage === 'workshop') void window.hakoWorkshop?.start();
}
function navigateAdmin(url, push = true) {
  const route = resolveAdminRoute(url.pathname);
  if (!route) return false;
  if (push && url.href === window.location.href) return true;
  window.hakoDialogs.cancelAll();
  window.hakoConnectionBackup?.cancel();
  if (push) window.history.pushState(null, '', url.pathname + url.search + url.hash);
  if (investmentPage !== route.investmentPage) resetInvestment();
  ({adminPage, currentPage, notificationPage, investmentPage} = route);
  notice('');
  if (csrf) {
    showPage(); loadCurrentPage();
    $('page-title').focus({preventScroll:true});
    if (push) window.scrollTo(0, 0);
  }
  return true;
}
document.addEventListener('click', event => {
  if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || !csrf) return;
  const link = event.target.closest?.('a[href]');
  if (!link || link.hasAttribute('download') || (link.target && link.target !== '_self')) return;
  const url = new URL(link.href, window.location.href);
  if (url.origin !== window.location.origin || !resolveAdminRoute(url.pathname)) return;
  if (url.pathname === window.location.pathname && url.search === window.location.search && url.hash) return;
  event.preventDefault(); navigateAdmin(url);
});
window.addEventListener('popstate', () => navigateAdmin(new URL(window.location.href), false));
window.hakoNavigation = {
  navigate(path) {
    const url = new URL(path, window.location.href);
    return url.origin === window.location.origin && navigateAdmin(url);
  }
};
let csrf = '', agentListing = null, selectedKey = null, refreshing = false;
let qrRequest = null, qrTimer = null, qrCountdown = null, qrGeneration = 0, qrStarting = false;
let requestAgentId = null;
const messages = {admin_login_required:'管理登录已到期，请重新扫码。',admin_not_configured:'请先在服务器手工配置 Console 公钥，然后重启服务。',login_request_expired:'二维码已过期，请刷新。',login_request_not_found:'登录请求已失效，请刷新二维码。',login_not_approved:'请在 Hako 核对确认码并批准登录。',approver_revoked:'批准登录的 Hako 会话已撤销，请重新扫码。',invalid_origin:'访问地址与服务器公开地址不一致，请通过配置的 HTTPS 地址访问。',invalid_csrf:'请求校验失败，请刷新页面后重试。',rate_limited:'请求过于频繁，请稍后重试。',duplicate_agent:'设备 ID 或公钥已经登记。',device_id_unavailable:'暂时无法分配设备 ID，请稍后重试。',agent_offline:'设备当前离线。',agent_disconnected:'设备连接已断开。',agent_timeout:'设备响应超时，动作可能仍在执行，请先确认结果。',agent_busy:'设备正在处理其他请求，请稍后重试。',unsupported_method:'设备不支持此能力或版本，请刷新设备状态。',too_many_requests:'并发请求过多，请稍后重试。',storage_unavailable:'保存失败，请检查服务端存储后重试。',too_many_admin_sessions:'管理会话过多，请稍后重试。'};
function notice(text, success = false) { $('notice').textContent = text; $('notice').className = success ? 'success' : ''; $('notice').hidden = !text; }
function stopQr() { qrGeneration++; clearTimeout(qrTimer); clearInterval(qrCountdown); qrRequest = null; $('copy-login').disabled = true; }
function qrOverlay(message, loading = false) {
  $('qr-overlay-message').textContent = message;
  $('refresh-qr-overlay').disabled = loading;
  $('qr-overlay').hidden = false;
}
function expireQr() {
  stopQr();
  qrOverlay('二维码已过期');
  $('qr-status').textContent = '二维码已过期';
  $('qr-expiry').textContent = '';
  $('refresh-qr').disabled = false;
}
function loggedIn(yes) {
  document.body.classList.toggle('is-authenticated', yes);
  $('session-check').hidden = true;
  $('landing-nav').hidden = yes;
  $('landing-grid').hidden = yes;
  $('dashboard').hidden = !yes;
  $('account-bar').hidden = !yes;
  if (yes) {
    showPage();
    stopQr();
    loadCurrentPage();
  } else {
    window.hakoDialogs.cancelAll();
    window.hakoConnectionBackup?.cancel();
    showNotificationFrame(false);
    document.title = 'Sora · 让设备与应用彼此连接';
    csrf = '';
    resetApplications();
    resetDatabaseManager();
    resetInvestment();
    window.hakoWorkshop?.reset();
    window.hakoTerminal?.reset();
    window.hakoFiles?.reset();
    agentListing = null;
    $('agent-list').replaceChildren();
    $('agent-search').value = '';
    $('agent-all').checked = true;
    requestAgentId = null;
    $('request-dialog').close();
    $('register-dialog').close();
    $('key-dialog').close();
  }
}
async function api(path, method = 'GET', data, passive = false, signal) {
  const session = csrf;
  const headers = { 'Content-Type':'application/json' };
  if (passive) headers['X-Hako-Passive'] = '1';
  if (method !== 'GET' && csrf) headers['X-CSRF-Token'] = csrf;
  const response = await fetch('/consilium/api/' + path, { method, headers, credentials:'same-origin', cache:'no-store', body:data === undefined ? undefined : JSON.stringify(data), signal:signal ? AbortSignal.any([signal, AbortSignal.timeout(20000)]) : AbortSignal.timeout(20000) });
  // Only the first 401 for the current signed-in session can restart login.
  if (response.status === 401 && session && session === csrf && !path.startsWith('login/')) {
    loggedIn(false);
    notice(messages.admin_login_required);
    void startQr();
    throw new Error(messages.admin_login_required, {cause:'admin_login_required'});
  }
  const result = await response.json();
  if (!response.ok) {
    throw new Error(messages[result.error] || result.message || '操作失败，请稍后重试。', { cause: result.error });
  }
  return result;
}
function node(tag, text, className) { const el = document.createElement(tag); if (text !== undefined) el.textContent = text; if (className) el.className = className; return el; }
function action(text, fn, className = '') { const el = node('button', text, className); el.type = 'button'; el.addEventListener('click', async () => { el.disabled = true; try { await fn(); } catch (e) { notice(e.message); } finally { el.disabled = false; } }); return el; }
function date(text) { return text ? new Date(text).toLocaleString('zh-CN', { hour12:false }) : '尚未连接'; }
function empty(target, text) { $(target).replaceChildren(node('p', text, 'empty')); }
function showKey(name, pem, filename) { selectedKey = {name,pem,filename}; $('key-name').textContent = name; $('key-pem').textContent = pem; $('key-dialog').showModal(); }
async function invokeAgent(id, method, version, params) {
  return api('agents/' + encodeURIComponent(id) + '/requests', 'POST', {method,version,params});
}
function showCommands(agent) {
  if (!Array.isArray(agent.capabilities) || !agent.capabilities.length) { notice('设备尚未提供可调用的能力，请等待 Agent 连接后刷新状态。'); return; }
  requestAgentId = agent.id;
  $('request-agent').textContent = agent.name;
  $('request-method').replaceChildren(...agent.capabilities.map(method => {
    const option = node('option', `${method.name} · v${method.version}`); option.value = method.name; option.dataset.version = method.version; return option;
  }));
  $('request-params').value = '{}'; $('request-result').textContent = ''; $('request-error').hidden = true;
  $('request-dialog').showModal();
}
function agentCard(agent) {
  const card = node('article', undefined, 'registry-card');
  const heading = node('div', undefined, 'registry-heading');
  const identity = node('div');
  identity.append(node('h2', agent.name), node('code', agent.id));
  heading.append(node('span', undefined, 'device-icon'), identity,
    node('span', agent.online ? '在线' : '离线', agent.online ? 'status active' : 'status'));

  const facts = node('dl', undefined, 'registry-facts');
  const hasCapabilities = Array.isArray(agent.capabilities);
  facts.append(
    node('dt', '最近活动'), node('dd', date(agent.lastSeen), 'agent-last-seen'),
    node('dt', '设备能力'), node('dd', hasCapabilities ? agent.capabilities.length + ' 项' : '尚未获取')
  );

  const actions = node('div', undefined, 'card-actions');
  const terminal = action('终端', () => window.hakoTerminal.open(agent), 'terminal-action');
  terminal.disabled = !agent.online;
  const files = action('文件管理', () => window.hakoFiles.open(agent));
  files.disabled = !agent.online || !window.hakoFiles.supports(agent);
  const invoke = action('调用能力', () => showCommands(agent));
  invoke.disabled = !agent.online || !hasCapabilities || !agent.capabilities.length;
  actions.append(terminal, files, invoke);

  const details = node('details', undefined, 'registry-details');
  const fingerprint = node('div', undefined, 'key-fingerprint');
  fingerprint.append('公钥指纹', node('code', agent.keyId));
  const management = node('div', undefined, 'card-actions');
  management.append(action('查看公钥', () => showKey(agent.name, agent.publicKeyPem, agent.id + '.public.pem')),
    action('移除设备', async () => {
      if (!await window.hakoDialogs.confirm(`移除「${agent.name}」？当前连接将立即断开。`, {title:'移除设备',confirmLabel:'移除',danger:true})) return;
      await api('agents/' + encodeURIComponent(agent.id), 'DELETE');
      await refresh();
      notice('Agent 已移除。', true);
    }, 'danger'));
  details.append(node('summary', '设备管理'), fingerprint, management);
  card.append(heading, facts, actions, details);
  return card;
}
function drawAgents() {
  if (!agentListing) return;
  const list = $('agent-list');
  const agents = agentListing.agents;
  const online = agents.filter(agent => agent.online).length;
  $('agent-count').textContent = agents.length;
  $('agent-active-count').textContent = online;
  $('agent-inactive-count').textContent = agents.length - online;
  if (!agents.length) {
    empty('agent-list', '还没有设备。点击「登记设备」添加 Agent 导出的公钥。');
    return;
  }
  const query = $('agent-search').value.trim().toLowerCase();
  const visible = agents.filter(agent => {
    if ($('agent-active').checked && !agent.online) return false;
    if ($('agent-inactive').checked && agent.online) return false;
    return [agent.name, agent.id].some(value => value.toLowerCase().includes(query));
  });
  if (!visible.length) {
    empty('agent-list', '没有符合条件的设备');
    return;
  }
  // Polling should preserve open panels, keyboard focus and pending actions.
  const existing = new Map(Array.from(list.children, card => [card.dataset.id, card]));
  const cards = visible.map(agent => {
    const previous = existing.get(agent.id);
    const snapshot = JSON.stringify([agent.name, agent.online, agent.keyId, agent.capabilities]);
    if (previous?.agentSnapshot === snapshot) {
      previous.querySelector('.agent-last-seen').textContent = date(agent.lastSeen);
      return previous;
    }
    const card = agentCard(agent);
    card.dataset.id = agent.id;
    card.agentSnapshot = snapshot;
    if (previous?.querySelector('details').open) card.querySelector('details').open = true;
    return card;
  });
  if (cards.length !== list.children.length || cards.some((card, i) => card !== list.children[i])) {
    list.replaceChildren(...cards);
  }
}
$('agent-filters').addEventListener('input', drawAgents);
async function refresh() {
  if (currentPage !== 'agents' || refreshing || !csrf) return;
  const session = csrf;
  refreshing = true;
  try {
    const result = await api('agents');
    if (csrf !== session) return;
    agentListing = result;
    window.hakoTerminal?.updateAgents(agentListing.agents);
    if (!$('files-page').hidden) window.hakoFiles.updateAgents(agentListing.agents);
    $('updated').textContent = '状态更新于 ' + date(agentListing.updatedAt);
    drawAgents();
  } finally { refreshing = false; }
}
async function startQr() {
  if (qrStarting || !$('dashboard').hidden) return;
  qrStarting = true; stopQr(); const generation = qrGeneration;
  $('refresh-qr').disabled = true; qrOverlay('正在生成二维码…', true); $('qr-status').textContent = '正在准备二维码…'; $('qr-code').textContent = '— — — — — —'; $('qr-expiry').textContent = '';
  try {
    const request = await api('login/requests','POST',{}); if (generation !== qrGeneration) return;
    qrRequest = request; $('copy-login').disabled = false; $('qr-code').textContent = request.confirmationCode;
    $('login-qr').onload = () => {
      if (generation !== qrGeneration) return;
      if (document.activeElement === $('refresh-qr-overlay')) $('refresh-qr').focus();
      $('qr-overlay').hidden = true;
    };
    $('login-qr').onerror = () => {
      if (generation !== qrGeneration) return;
      stopQr(); qrOverlay('二维码加载失败'); $('qr-status').textContent = '请刷新二维码重试';
    };
    $('login-qr').src = '/consilium/api/login/requests/' + request.id + '/qr'; $('login-qr').hidden = false; $('qr-status').textContent = '等待 Hako 扫码';
    const countdown = () => {
      if (generation !== qrGeneration) return false;
      const left = Math.max(0,Math.ceil((Date.parse(request.expiresAt) - Date.now()) / 1000));
      if (!left) { expireQr(); return false; }
      $('qr-expiry').textContent = `${left} 秒后过期`; return true;
    };
    if (!countdown()) return;
    qrCountdown = setInterval(countdown,1000);
    const poll = async () => {
      if (generation !== qrGeneration) return;
      try {
        const state = await api('login/requests/' + request.id); if (generation !== qrGeneration) return;
        if (state.status === 'denied') { stopQr(); qrOverlay('此次登录已拒绝'); $('qr-status').textContent = '请刷新二维码重新登录'; $('qr-expiry').textContent = ''; return; }
        if (state.status === 'approved') {
          clearInterval(qrCountdown);
          $('refresh-qr').disabled = true; $('qr-status').textContent = '已批准，正在建立会话…';
          let result;
          try { result = await api('login/requests/' + request.id + '/complete','POST',{}); }
          catch (error) { try { result = await api('session'); } catch { throw error; } }
          if (generation !== qrGeneration) return;
          csrf = result.csrfToken; $('account').textContent = result.username; loggedIn(true); notice(''); return;
        }
        $('qr-status').textContent = state.status === 'scanned' ? '已扫码，请在 Hako 核对确认码并批准登录' : '等待 Hako 扫码';
        qrTimer = setTimeout(poll,request.pollIntervalMs);
      } catch (e) { if (generation === qrGeneration) {
        if (e.message === messages.login_request_expired || e.message === messages.login_request_not_found) { expireQr(); return; }
        stopQr(); qrOverlay('请重新生成二维码'); $('qr-status').textContent = e.message; notice(e.message);
      } }
      finally { $('refresh-qr').disabled = false; }
    };
    qrTimer = setTimeout(poll,request.pollIntervalMs);
  } catch (e) { if (generation === qrGeneration) { qrOverlay('暂时无法生成二维码'); $('qr-status').textContent = '请点击刷新重试'; notice(e.message); } }
  finally { qrStarting = false; $('refresh-qr').disabled = false; }
}
$('refresh-qr').addEventListener('click',startQr);
$('refresh-qr-overlay').addEventListener('click',startQr);
$('copy-login').addEventListener('click',async () => { if (!qrRequest) return; try { await navigator.clipboard.writeText(qrRequest.qrPayload); notice('已复制，请在 Hako 扫码页粘贴登录请求并核对确认码。',true); } catch { notice('无法访问剪贴板，请用 Hako 扫码。'); } });
$('logout').addEventListener('click',async () => { try { await api('logout','POST',{}); loggedIn(false); notice('已退出管理。',true); await startQr(); } catch (e) { notice(e.message); } });
$('refresh').addEventListener('click',() => refresh().catch(e => notice(e.message)));
function register() { $('register-form').reset(); $('register-error').hidden = true; $('register-title').textContent = '登记设备代理'; $('key-hint').textContent = '请使用 Agent 导出的 RSA 公钥（2048–8192 位）。'; $('register-dialog').showModal(); }
$('open-agent').addEventListener('click',register);
$('close-register').addEventListener('click',() => $('register-dialog').close()); $('close-key').addEventListener('click',() => $('key-dialog').close());
$('public-key-file').addEventListener('change',async event => { try { const file = event.target.files[0]; if (!file) return; if (file.size > 16384) throw new Error('公钥文件过大。'); const text = await file.text(); if (/PRIVATE KEY/.test(text)) throw new Error('请选择公钥文件，不要上传私钥。'); $('register-form').elements.publicKeyPem.value = text; $('register-error').hidden = true; } catch (e) { $('register-error').textContent = e.message; $('register-error').hidden = false; } });
$('register-form').addEventListener('submit',async event => {
  event.preventDefault(); const form = event.currentTarget, button = form.querySelector('button[type=submit]'); button.disabled = true; $('register-error').hidden = true;
  try { const values = new FormData(form); const data = {name:values.get('name'),publicKeyPem:values.get('publicKeyPem')}; if (/PRIVATE KEY/.test(data.publicKeyPem)) throw new Error('请提供公钥，不要上传私钥。'); await api('agents','POST',data); $('register-dialog').close(); await refresh(); notice('公钥已登记，即时生效。',true); }
  catch (e) { $('register-error').textContent = e.message; $('register-error').hidden = false; } finally { button.disabled = false; }
});
$('download-key').addEventListener('click',() => { if (!selectedKey) return; const url = URL.createObjectURL(new Blob([selectedKey.pem],{type:'application/x-pem-file'})); const a = node('a'); a.href = url; a.download = selectedKey.filename; a.click(); setTimeout(() => URL.revokeObjectURL(url),1000); });
$('request-method').addEventListener('change', () => { $('request-params').value = '{}'; $('request-result').textContent = ''; $('request-error').hidden = true; });
$('close-request').addEventListener('click', () => $('request-dialog').close());
$('request-form').addEventListener('submit', async event => {
  event.preventDefault(); const button = $('execute-request'); button.disabled = true;
  $('request-error').hidden = true; $('request-result').textContent = '';
  const agentId = requestAgentId, method = $('request-method').value;
  try {
    const params = JSON.parse($('request-params').value);
    if (!params || typeof params !== 'object' || Array.isArray(params)) throw new Error('参数必须是 JSON 对象。');
    const version = Number($('request-method').selectedOptions[0]?.dataset.version);
    const result = await invokeAgent(agentId, method, version, params);
    $('request-result').textContent = JSON.stringify(result, null, 2);
  } catch (e) { $('request-error').textContent = e.message; $('request-error').hidden = false; }
  finally { button.disabled = false; }
});
setInterval(() => { if (!document.hidden && csrf) refresh().catch(e => notice(e.message)); },10000);
async function checkSession() {
  $('session-status').textContent = '正在检查管理会话…';
  $('session-retry').hidden = true;
  let result;
  try {
    result = await api('session');
  } catch (e) {
    if (e.cause === 'admin_login_required' || e.cause === 'admin_not_configured') {
      loggedIn(false);
      if (e.cause === 'admin_not_configured') notice(e.message);
      await startQr();
    } else {
      $('session-status').textContent = e.cause ? e.message : '暂时无法检查管理会话，请重试。';
      $('session-retry').hidden = false;
    }
    return;
  }
  csrf = result.csrfToken;
  $('account').textContent = result.username;
  loggedIn(true);
}
$('session-retry').addEventListener('click', checkSession);
document.addEventListener('DOMContentLoaded', checkSession, {once:true});
