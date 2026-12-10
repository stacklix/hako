'use strict';
(() => {
  let enabled = false, epoch = 0, computer = '', computers = [], applications = [], sessions = [], models = [];
  let catalogCursor = null, catalogBusy = false, catalogVersion = 0, selected = null, stream = null, reconnect = null;
  let streamVersion = 0, previewURL = null, approvalSignature = '', sessionFilter = 'active';
  const conversations = new Map(), collapsed = new Set();
  const localCatalog = new Map();
  let localCatalogOrder = 0;
  const planNarrow = window.matchMedia('(max-width:1200px)');
  let planExpanded = false, planDrawerOpen = false, planSignature = '', planIdentity = '', sidechatOpen = false;
  let prototypeOpen = false, prototypeChoice = null, prototypeRequest = 0;
  const imageQueue = [];
  let imageReads = 0;
  function loadImages() {
    while (enabled && imageReads < 3 && imageQueue.length) {
      const tile = imageQueue.shift(); imageReads++;
      void tile.loadImage().finally(() => { imageReads--; loadImages(); });
    }
  }
  const imageObserver = new IntersectionObserver(entries => {
    for (const entry of entries) if (entry.isIntersecting) {
      imageObserver.unobserve(entry.target);
      imageQueue.push(entry.target);
    }
    loadImages();
  }, {root:$('workshop-transcript'), rootMargin:'300px'});
  const running = state => ['starting', 'running', 'waiting', 'finishing', 'queued', 'steering'].includes(state);
  const stateName = state => ({starting:'正在启动', running:'执行中', waiting:'等待确认', finishing:'正在收尾', queued:'排队中', paused:'已暂停', completed:'已完成', interrupted:'已停止', failed:'执行失败', unknown:'结果待核对', idle:'就绪', sent:'已发送', steered:'已追加', cancelled:'已取消'})[state] || state || '就绪';
  const current = view => enabled && csrf && selected === view;
  const online = () => computers.some(item => item.id === computer && item.online);
  const key = (pc, app, thread) => JSON.stringify([pc, app, thread || 'new']);
  const error = message => { $('workshop-error').textContent = message; $('workshop-error').hidden = !message; };
  function connectionRecovered(view) {
    if (current(view) && view.connectionIssue && $('workshop-error').textContent === view.connectionIssue) error('');
    view.connectionIssue = '';
  }
  function button(text, callback, className = 'quiet') {
    return action(text, async () => { try { await callback(); } catch (e) { if (enabled) error(e.message); } }, className);
  }
  async function call(pc, method, params = {}, passive = true) {
    const session = csrf, generation = epoch;
    if (!passive) await api('session');
    if (!enabled || csrf !== session || generation !== epoch) throw new Error('登录状态已变化，请重新打开会话。');
    const result = await window.hakoWorkshopConnection.call(pc, method, params, passive);
    if (!enabled || csrf !== session || generation !== epoch) throw new Error('登录状态已变化，请重新打开会话。');
    return result;
  }
  const defaultsKey = 'hako.workshop.defaults.v1';
  function globalDefaults() {
    try {
      const value = JSON.parse(localStorage.getItem(defaultsKey) || '{}');
      return {model:typeof value.model === 'string' ? value.model : '', effort:typeof value.effort === 'string' ? value.effort : '',
        tier:typeof value.tier === 'string' ? value.tier : '', delivery:value.delivery === 'steer' ? 'steer' : 'queue'};
    } catch { return {model:'', effort:'', tier:'', delivery:'queue'}; }
  }
  const settingsKey = (pc, app, thread) => 'hako.workshop.settings.v1:' + key(pc, app, thread);
  const settingFields = ['model', 'effort', 'tier', 'permission', 'name', 'prompt'];
  function savedSettings(pc, app, thread) {
    try {
      const saved = JSON.parse(localStorage.getItem(settingsKey(pc, app, thread)) || '{}');
      return Object.fromEntries(settingFields.filter(field => typeof saved[field] === 'string').map(field => [field, saved[field]]));
    } catch { return {}; }
  }
  function persistSettings(view) {
    try { localStorage.setItem(settingsKey(view.computer, view.app.id, view.thread), JSON.stringify(Object.fromEntries(settingFields.map(field => [field, view[field]])))); }
    catch { if (current(view)) error('无法保存会话设置，请检查浏览器存储空间或权限。'); }
  }
  function viewFor(app, session, worktree) {
    if (!session && !worktree) worktree = app.worktrees?.find(tree => tree.isMain && !tree.missing);
    const draftId = worktree ? 'new:' + worktree.id : '';
    const id = key(computer, app.id, session?.id || draftId);
    if (!conversations.has(id)) conversations.set(id, {
      computer, app, thread:session?.id || '', draftId, cwd:session?.cwd || worktree?.path || app.path,
      worktreeId:session ? '' : worktree?.id || '', title:session?.title || '新会话', archived:$('workshop-archived').checked,
      history:[], live:new Map(), followups:[], approvals:[], artifacts:[], images:new Map(), operation:session?.operationId || '', operationInfo:null,
      cursor:0, historyCursor:null, historyLoaded:false, loading:false, state:session?.state || 'idle',
      draft:'', attachments:[], pending:null, sending:false, preparing:false, questionId:'', model:'', effort:'', tier:'', permission:'auto', name:'', prompt:'',
      ...(({model, effort, tier}) => ({model, effort, tier}))(globalDefaults()),
      ...savedSettings(computer, app.id, session?.id)
    });
    const view = conversations.get(id);
    view.app = app;
    if (session?.cwd) view.cwd = session.cwd;
    view.archived = $('workshop-archived').checked;
    return view;
  }
  function saveDraft() {
    if (!selected) return;
    selected.draft = $('workshop-message').value;
  }
  function bindConversationThread(view, thread) {
    if (!thread || view.thread === thread) return false;
    conversations.delete(key(view.computer,view.app.id,view.thread || view.draftId));
    view.thread = thread; conversations.set(key(view.computer,view.app.id,view.thread),view); persistSettings(view);
    return true;
  }
  function stopStream() {
    streamVersion++;
    stream?.close(); stream = null;
    clearTimeout(reconnect); reconnect = null;
  }
  function readKey(pc, thread) { return 'hako.workshop.read.v1:' + JSON.stringify([pc, thread]); }
  function observeSessions(pc, values) {
    try {
      const baselineKey = 'hako.workshop.read-baseline.v1:' + JSON.stringify(pc);
      let baseline = Number(localStorage.getItem(baselineKey));
      if (!Number.isFinite(baseline) || baseline <= 0) {
        baseline = Math.floor(Date.now() / 1000); localStorage.setItem(baselineKey, String(baseline));
      }
      for (const session of values) {
        const id = readKey(pc, session.id);
        if (localStorage.getItem(id) !== null) continue;
        if (running(session.state)) localStorage.setItem(id, 'in-progress');
        else if (session.state === 'completed' && session.completionId && (!Number.isFinite(session.updatedAt) || session.updatedAt <= baseline))
          localStorage.setItem(id, session.completionId);
      }
    } catch { /* Keep the catalog usable when browser storage is unavailable. */ }
  }
  function isUnread(session) {
    if (session.state !== 'completed' || !session.completionId) return false;
    try { return localStorage.getItem(readKey(computer, session.id)) !== session.completionId; }
    catch { return true; }
  }
  function markRead(view, completionId) {
    const target = $('workshop-transcript');
    if (!completionId || !current(view) || document.hidden || target.scrollHeight - target.clientHeight - target.scrollTop >= 100) return false;
    try {
      const id = readKey(view.computer, view.thread);
      if (localStorage.getItem(id) === completionId) return false;
      localStorage.setItem(id, completionId); return true;
    } catch { error('无法保存已读状态，请检查浏览器存储空间或权限。'); return false; }
  }
  function sessionActive(app, session) {
    const view = session.localView || conversations.get(key(computer, app.id, session.id));
    const updatedAt = Number(session.updatedAt);
    return running(session.localView || selected === view ? view.state : session.state) ||
      (Number.isFinite(updatedAt) && updatedAt > 0 && updatedAt >= Math.floor(Date.now() / 1000) - 30 * 60);
  }
  function rememberAcceptedSession(view, newOperation) {
    if (!view.operation) return;
    const now = Math.floor(Date.now() / 1000);
    localCatalog.set(view,{acceptedAt:now,updatedAt:now,newOperation,order:++localCatalogOrder});
    collapsed.delete(view.app.id);
  }
  function sidebarSessions() {
    const values = new Map(sessions.map(item => [item.id,item]));
    for (const [view,receipt] of localCatalog) {
      if (view.computer !== computer || view.archived !== $('workshop-archived').checked) continue;
      const id = view.thread || 'operation:' + view.operation, remote = values.get(id);
      values.set(id,{...remote,id,applicationId:view.app.id,title:view.title,cwd:view.cwd,state:view.state,operationId:view.operation,
        updatedAt:Math.max(remote?.updatedAt || 0,receipt.updatedAt),lastSentAt:Math.max(remote?.lastSentAt || 0,receipt.acceptedAt),
        localOrder:receipt.order,localView:view});
    }
    return [...values.values()].sort((a,b) => b.lastSentAt - a.lastSentAt || (b.localOrder || 0) - (a.localOrder || 0) || a.id.localeCompare(b.id));
  }
  function drawProjects() {
    const content = [], catalog = sidebarSessions(), projects = new Map(applications.map(app => [app.id,app]));
    for (const item of catalog) if (item.localView) projects.set(item.applicationId,projects.get(item.applicationId) || item.localView.app);
    for (const app of projects.values()) {
      const all = catalog.filter(item => item.applicationId === app.id && (sessionFilter === 'all' || sessionActive(app, item)));
      if (sessionFilter === 'active' && !all.length) continue;
      const group = node('details', undefined, 'workshop-project');
      group.open = !collapsed.has(app.id);
      const summary = node('summary'); summary.append(node('strong', app.name));
      summary.append(node('span', String(all.length)));
      if (!$('workshop-archived').checked) {
        const create = node('button', '＋', 'workshop-project-new'); create.type = 'button';
        create.title = '新建会话'; create.setAttribute('aria-label', '在 ' + app.name + ' 中新建会话');
        create.disabled = !online();
        create.addEventListener('click', async event => {
          event.preventDefault(); event.stopPropagation();
          create.disabled = true;
          try { await openConversation(app); } catch (e) { if (enabled) error(e.message); }
          finally { create.disabled = !online(); }
        });
        summary.append(create);
      }
      group.addEventListener('toggle', () => { if (group.open) collapsed.delete(app.id); else collapsed.add(app.id); });
      group.append(summary);
      for (const session of all) {
        const view = session.localView || conversations.get(key(computer, app.id, session.id));
        const row = button('', () => openConversation(app, session), 'workshop-session');
        row.title = session.title;
        if (view?.draft || view?.attachments.length || view?.pending) row.classList.add('has-draft');
        row.setAttribute('aria-current', String(view ? selected === view : selected?.computer === computer && selected?.thread === session.id));
        row.append(node('strong', session.title));
        const state = session.localView || selected === view ? view.state : session.state;
        if (running(state) || state === 'unknown' || state === 'failed') row.append(node('span', stateName(state), 'workshop-session-state'));
        else if (isUnread(session)) row.append(node('span', '未读', 'workshop-session-state'));
        group.append(row);
      }
      if (!all.length) group.append(node('p', $('workshop-archived').checked ? '没有已归档会话' : '开始这个项目的第一段会话', 'empty'));
      content.push(group);
    }
    if (!content.length) content.push(node('p', online() ? (sessionFilter === 'active' ? (catalogCursor ? '正在查找进行中的会话…' : '没有进行中的会话。') : '电脑尚未发现项目。') : '选择在线电脑以读取项目。', 'empty'));
    $('workshop-projects').replaceChildren(...content);
  }
  async function refreshComputers() {
    const generation = epoch, selectionVersion = catalogVersion;
    await api('session', 'GET', undefined, true);
    if (!enabled || generation !== epoch || selectionVersion !== catalogVersion) return;
    const result = await window.hakoWorkshopConnection.connect();
    if (!enabled || generation !== epoch || selectionVersion !== catalogVersion) return;
    computers = result;
    const previous = computer;
    if (!computers.some(item => item.id === computer)) computer = computers.find(item => item.selected)?.id || computers.find(item => item.online)?.id || computers[0]?.id || '';
    const selectedComputer = computers.find(item => item.id === computer);
    $('workshop-computer-name').textContent = selectedComputer ? selectedComputer.name + (selectedComputer.online ? ' · 在线' : ' · 离线') : '尚未配置电脑';
    if ($('workshop-connection-dialog').open) drawConnectionList();
    if (computer !== previous) { saveDraft(); stopStream(); selected = null; applications = []; sessions = []; models = []; catalogCursor = null; }
    if (!online()) {
      stopStream();
      $('workshop-catalog-status').textContent = computers.length ? (computers.find(item => item.id === computer)?.error || '工坊离线，电脑重新连接后可继续。') : '点击「连接设置」，填写工坊公网地址。设置仅保存在当前浏览器。';
      drawProjects(); drawConversation();
    }
  }
  async function refreshCatalog(more = false, passive = true) {
    if (!enabled || !online() || catalogBusy) return;
    catalogBusy = true;
    const pc = computer, generation = catalogVersion, archived = $('workshop-archived').checked;
    $('workshop-refresh').disabled = true;
    $('workshop-catalog-status').textContent = '正在读取项目与会话…';
    let loadedPage = false;
    try {
      const params = {archived}; if (more && catalogCursor) params.cursor = catalogCursor;
      const result = await call(pc, 'applications.list', params, passive);
      if (pc !== computer || generation !== catalogVersion) return;
      if (more && result.nextCursor && result.nextCursor === catalogCursor) throw new Error('会话列表游标未前进，请重试。');
      loadedPage = true; observeSessions(pc, result.sessions); applications = result.applications;
      for (const [view,receipt] of localCatalog) {
        if (view.computer !== pc) continue;
        const indexed = result.sessions.find(item => item.applicationId === view.app.id && item.operationId === view.operation && (receipt.newOperation || item.lastSentAt >= receipt.acceptedAt) && (!view.thread || item.id === view.thread));
        if (indexed) {
          const bound = bindConversationThread(view,indexed.id); localCatalog.delete(view);
          if (bound && current(view)) drawControls(view);
        }
      }
      sessions = more ? [...new Map([...sessions, ...result.sessions].map(item => [item.id, item])).values()] : result.sessions;
      sessions.sort((a, b) => b.lastSentAt - a.lastSentAt || a.id.localeCompare(b.id));
      catalogCursor = result.nextCursor;
      $('workshop-catalog-status').textContent = `${applications.length} 个项目 · ${sidebarSessions().length} 个会话`;
      drawProjects();
    } catch (e) {
      if (enabled && pc === computer && generation === catalogVersion) $('workshop-catalog-status').textContent = e.message;
    } finally {
      catalogBusy = false;
      $('workshop-refresh').disabled = false;
      if (enabled && generation !== catalogVersion) void refreshCatalog();
      else if (enabled && loadedPage && catalogCursor && (sessionFilter === 'active' || $('workshop-sidebar').scrollHeight <= $('workshop-sidebar').clientHeight + 1)) void refreshCatalog(true, passive);
    }
  }
  async function loadModels() {
    const pc = computer;
    try {
      const result = await call(pc, 'models.list');
      if (pc !== computer) return;
      models = result.models; drawModelOptions();
    } catch (e) { if (enabled && pc === computer) error('模型列表读取失败：' + e.message); }
  }
  function options(target, items, value, fallback) {
    $(target).replaceChildren(...items.map(item => { const option = node('option', item.name); option.value = item.id; return option; }));
    $(target).value = items.some(item => item.id === value) ? value : fallback;
  }
  function drawModelOptions() {
    const modelId = selected?.model || models.find(item => item.isDefault)?.id || '';
    const available = [{id:'',name:'Codex 默认'}, ...models];
    if (modelId && !available.some(item => item.id === modelId)) available.push({id:modelId,name:modelId});
    options('workshop-model', available, modelId, '');
    drawModelDetails();
  }
  function drawModelDetails() {
    const model = models.find(item => item.id === $('workshop-model').value), effort = selected?.effort || '', tier = selected?.tier || '';
    const efforts = [{id:'',name:'默认'}, ...(model?.reasoningEfforts || []).map(item => ({id:item.id,name:item.id}))];
    const tiers = [{id:'',name:'默认'}, ...(model?.serviceTiers || [])];
    if (effort && !efforts.some(item => item.id === effort)) efforts.push({id:effort,name:effort});
    if (tier && !tiers.some(item => item.id === tier)) tiers.push({id:tier,name:tier});
    options('workshop-effort', efforts, effort, ''); options('workshop-tier', tiers, tier, '');
  }
  async function openConversation(app, session, worktree) {
    if (session?.localView && session.localView.computer !== computer) return;
    saveDraft(); stopStream(); error('');
    if (!session && $('workshop-archived').checked) {
      $('workshop-archived').checked = false; catalogVersion++; sessions = []; catalogCursor = null; void refreshCatalog(false, false);
    }
    selected = session?.localView || viewFor(app, session, worktree);
    planDrawerOpen = false;
    const view = selected;
    drawProjects(); drawConversation();
    if (view.thread) await loadHistory(view);
    if (current(view) && view.operation) startStream(view);
  }
  const worktreeStates = new Map();
  let worktreeView = null;
  const workspacePath = path => (path || '').replace(/\\/g, '/').replace(/\/+$/, '').toLowerCase();
  function workspaceState(view) {
    const id = JSON.stringify([view.computer, view.app.id]);
    if (!worktreeStates.has(id)) worktreeStates.set(id, {trees:view.app.worktrees || [], branches:[], loaded:false, loading:false, busy:false, pending:null, error:''});
    return worktreeStates.get(id);
  }
  function currentWorktree(view) {
    const path = workspacePath(view.cwd);
    return workspaceState(view).trees.filter(tree => path === workspacePath(tree.path) || path.startsWith(workspacePath(tree.path) + '/'))
      .sort((a, b) => b.path.length - a.path.length)[0];
  }
  function worktreeName(tree) { return tree.branch || tree.path.replace(/\\/g, '/').split('/').filter(Boolean).pop() || '游离 HEAD'; }
  function drawWorktree(view) {
    const target = $('workshop-worktree-open');
    target.hidden = !view; target.disabled = !view || !online();
    if (!view) return;
    const tree = currentWorktree(view);
    target.textContent = '⑂ ' + (tree ? worktreeName(tree) : view.cwd?.replace(/\\/g, '/').split('/').filter(Boolean).pop() || '工作区') + ' ▾';
    target.title = (tree?.path || view.cwd || '') + (tree?.isMain ? ' · 主工作区' : '');
    target.setAttribute('aria-label', '切换 worktree，当前：' + (tree ? worktreeName(tree) : view.cwd || '工作区'));
  }
  function worktreeVisible(view) { return current(view) && worktreeView === view && $('workshop-worktree-dialog').open; }
  function drawWorktreeDialog(view) {
    if (!worktreeVisible(view)) return;
    const state = workspaceState(view), currentTree = currentWorktree(view);
    $('workshop-worktree-current').textContent = '当前目录：' + view.cwd;
    $('workshop-worktree-note').textContent = view.thread ? '选择其他 worktree 会打开新会话，当前会话保留原工作区。' : '新会话将在所选 worktree 中执行。';
    $('workshop-worktree-status').textContent = state.error || (state.loading ? '正在读取 worktree…' : '');
    $('workshop-worktree-refresh').disabled = state.loading || state.busy;
    $('workshop-worktree-list').replaceChildren(...state.trees.map(tree => {
      const row = node('div', undefined, 'workshop-worktree-row');
      const info = node('div');
      info.append(node('strong', worktreeName(tree) + (tree.isMain ? ' · 主工作区' : '')), node('small', tree.path));
      const details = [tree.missing ? '目录不存在' : '', tree.locked ? '已锁定' : '', Number.isInteger(tree.changes) ? tree.changes + ' 项更改' : ''].filter(Boolean);
      if (details.length) info.append(node('small', details.join(' · ')));
      const same = tree.id === currentTree?.id;
      const choose = button(same ? '当前' : '切换', async () => {
        if (!worktreeVisible(view) || state.busy || state.loading || state.pending || tree.missing) return;
        $('workshop-worktree-dialog').close();
        if (!same) await openConversation(view.app, undefined, tree);
      });
      choose.disabled = same || tree.missing || state.loading || state.busy || !!state.pending;
      row.append(info, choose); return row;
    }));
    if (!state.trees.length && !state.loading) $('workshop-worktree-list').append(node('p', '暂无可用 worktree。', 'empty'));
    const basis = state.pending?.baseBranch || $('workshop-worktree-base').value || currentTree?.branch;
    options('workshop-worktree-base', state.branches.map(branch => ({id:branch, name:branch})), basis, state.branches[0] || '');
    for (const id of ['branch', 'base']) $('workshop-worktree-' + id).disabled = state.loading || state.busy || !!state.pending || !state.loaded;
    $('workshop-worktree-create').disabled = state.loading || state.busy || !state.loaded || !state.branches.length;
    $('workshop-worktree-create').textContent = state.busy ? '正在创建…' : state.pending ? '重试创建' : '创建并切换';
    $('workshop-worktree-pending').hidden = !state.pending;
    $('workshop-worktree-add').open = !!state.pending || $('workshop-worktree-add').open;
  }
  async function loadWorktrees(view) {
    const state = workspaceState(view);
    if (state.loading || state.busy) return;
    state.loading = true; state.error = ''; drawWorktreeDialog(view);
    try {
      const result = await call(view.computer, 'worktrees.list', {applicationId:view.app.id});
      state.trees = result.worktrees; state.branches = result.branches; state.loaded = true;
      view.app.worktrees = result.worktrees;
      if (current(view)) drawWorktree(view);
    } catch (e) { state.error = e.message; }
    finally { state.loading = false; drawWorktreeDialog(view); }
  }
  $('workshop-worktree-open').addEventListener('click', () => {
    if (!selected || !online()) return;
    worktreeView = selected;
    const state = workspaceState(selected);
    $('workshop-worktree-branch').value = state.pending?.branch || '';
    $('workshop-worktree-add').open = !!state.pending;
    $('workshop-worktree-dialog').showModal(); drawWorktreeDialog(selected); void loadWorktrees(selected);
  });
  $('workshop-worktree-close').addEventListener('click', () => $('workshop-worktree-dialog').close());
  $('workshop-worktree-refresh').addEventListener('click', () => { if (worktreeView && worktreeVisible(worktreeView)) void loadWorktrees(worktreeView); });
  $('workshop-worktree-edit').addEventListener('click', () => {
    if (!worktreeView || !worktreeVisible(worktreeView)) return;
    const state = workspaceState(worktreeView);
    if (state.busy || state.loading) return;
    state.pending = null; state.error = ''; drawWorktreeDialog(worktreeView);
  });
  $('workshop-worktree-form').addEventListener('submit', async event => {
    event.preventDefault();
    const view = worktreeView;
    if (!view || !worktreeVisible(view) || !online()) return;
    const state = workspaceState(view);
    if (state.busy || state.loading || !state.loaded) return;
    if (!state.pending) {
      const branch = $('workshop-worktree-branch').value.trim(), baseBranch = $('workshop-worktree-base').value;
      if (!branch || !baseBranch) { state.error = '请填写新分支并选择起始分支。'; drawWorktreeDialog(view); return; }
      state.pending = {applicationId:view.app.id, requestId:crypto.randomUUID(), branch, baseBranch};
    }
    state.busy = true; state.error = ''; drawWorktreeDialog(view);
    try {
      const tree = await call(view.computer, 'worktrees.create', {...state.pending}, false);
      if (!tree?.id || !tree.path) throw new Error('创建结果不完整，请核对后重试。');
      state.trees = [...state.trees.filter(item => item.id !== tree.id), tree];
      if (!state.branches.includes(tree.branch)) state.branches.push(tree.branch);
      view.app.worktrees = state.trees; state.pending = null;
      if (worktreeVisible(view)) { $('workshop-worktree-dialog').close(); await openConversation(view.app, undefined, tree); }
    } catch (e) {
      if (['invalid_params', 'worktree_branch_invalid', 'worktree_request_conflict'].includes(e.cause)) state.pending = null;
      state.error = e.message;
    } finally { state.busy = false; drawWorktreeDialog(view); }
  });
  async function loadHistory(view, more = false) {
    if (!view.thread || view.loading) return;
    view.loading = true;
    if (current(view)) $('workshop-history-more').disabled = true;
    try {
      const params = {threadId:view.thread}; if (more && view.historyCursor) params.cursor = view.historyCursor;
      const result = await call(view.computer, 'history.read', params);
      const loaded = view.historyLoaded;
      view.history = mergeHistory(view.history, result.entries, more);
      if (more || !loaded) view.historyCursor = result.nextCursor;
      view.historyLoaded = true; view.artifacts = result.artifacts;
      if (!more) { view.latestCompletionId = result.completionId; if (markRead(view, view.latestCompletionId)) drawProjects(); }
      if (result.operationId && view.operation !== result.operationId) {
        view.operation = result.operationId; view.operationInfo = null; view.cursor = 0; view.live.clear(); view.approvals = []; view.followups = [];
        if (current(view)) { stopStream(); startStream(view); }
      }
      if (current(view)) {
        if (!view.operation) connectionRecovered(view);
        drawTranscript(view, !more);
      }
    } catch (e) { if (current(view)) error(e.message); }
    finally { view.loading = false; if (current(view)) { $('workshop-history-more').disabled = false; $('workshop-history-more').hidden = !view.historyCursor; drawControls(view); } }
  }
  function preserveItemTiming(entry, previous) {
    if (!previous || entry.id !== previous.id || entry.turnId && previous.turnId && entry.turnId !== previous.turnId) return entry;
    return {...entry, turnId:entry.turnId ?? previous.turnId,
      startedAtMs:previous.startedAtMs ?? entry.startedAtMs, completedAtMs:entry.completedAtMs ?? previous.completedAtMs,
      turn:previous.turn?.state === 'completed' && entry.turn?.state !== 'completed' ? previous.turn : entry.turn ?? previous.turn};
  }
  function orderedEntries(entries) {
    // Native history can place long-running items at completion. Sort their
    // timeline slots by first start within each turn; structural rows stay put.
    const slots = new Map(), result = [...entries];
    entries.forEach((entry, index) => {
      if (!entry.turnId || !Number.isSafeInteger(entry.startedAtMs) || entry.startedAtMs <= 0 || entry.startedAtMs > 253402300799999 ||
          entry.plan || entry.agents || ['turn', 'followup', 'notice', 'plan', 'subagents', 'subagentGroup'].includes(entry.kind)) return;
      if (!slots.has(entry.turnId)) slots.set(entry.turnId, []);
      slots.get(entry.turnId).push(index);
    });
    for (const indices of slots.values()) {
      const sorted = [...indices].sort((a, b) => entries[a].startedAtMs - entries[b].startedAtMs || a - b);
      indices.forEach((destination, index) => { result[destination] = entries[sorted[index]]; });
    }
    return result;
  }
  function mergeHistory(existing, page, older = false) {
    const replaced = new Set(page.map(entry => entry.replacesId).filter(Boolean));
    const result = existing.filter(entry => !replaced.has(entry.id));
    const anchor = page.findLast(entry => result.some(item => item.id === entry.id))?.id;
    let next;
    for (const entry of [...page].reverse()) {
      const index = result.findIndex(item => item.id === entry.id);
      if (index >= 0) {
        const old = result[index], value = preserveItemTiming(entry, old);
        result[index] = entry.role === 'assistant' && old.text?.length > entry.text?.length && old.text.startsWith(entry.text) ? {...value, text:old.text} : value;
      } else {
        const nextIndex = result.findIndex(item => item.id === next), anchorIndex = result.findIndex(item => item.id === anchor);
        result.splice(nextIndex >= 0 ? nextIndex : anchorIndex >= 0 ? anchorIndex + 1 : older ? 0 : result.length, 0, entry);
      }
      next = entry.id;
    }
    // Reconcile the page's relative order before restoring start-time order.
    let previous;
    for (const entry of page) {
      const before = result.findIndex(item => item.id === previous), index = result.findIndex(item => item.id === entry.id);
      if (before >= 0 && index < before) { const [value] = result.splice(index, 1); result.splice(before, 0, value); }
      previous = entry.id;
    }
    return orderedEntries(result);
  }
  function mergedEntries(view) {
    const entries = [...view.history];
    for (const entry of view.live.values()) {
      const index = entries.findIndex(item => item.id === entry.id || item.id === entry.replacesId);
      if (index >= 0) entries[index] = preserveItemTiming(entry, entries[index]);
      else entries.push(entry);
    }
    return orderedEntries(entries.filter(entry => entry.kind !== 'followup' || entry.state !== 'cancelled'));
  }
  function executionPlan(view, entries) {
    // Operation metadata owns the current turn, including while a new turn is starting.
    // Message-level turn snapshots can be stale after an appended message.
    const turn = view.operation ? view.operationInfo?.turnId
      : entries.findLast(entry => entry.kind !== 'followup' && (entry.turnId || entry.kind === 'turn' && entry.turn?.id));
    const turnId = typeof turn === 'string' ? turn : turn?.turnId || turn?.turn?.id;
    if (!turnId) return null;
    const entry = entries.findLast(entry => entry.kind === 'plan' && entry.turnId === turnId && Array.isArray(entry.plan));
    return entry?.plan.length ? entry : null;
  }
  function planSummary(entry) {
    return entry.plan.find(step => step.status === 'inProgress')?.step
      || entry.plan.find(step => step.status === 'pending')?.step || '全部步骤已完成';
  }
  function planSteps(entry) {
    const content = node('div', undefined, 'workshop-plan-details');
    if (entry.text) content.append(node('p', entry.text, 'workshop-plan-explanation'));
    const list = node('ol', undefined, 'workshop-plan-steps');
    for (const step of entry.plan) {
      const status = {pending:'待开始', inProgress:'进行中', completed:'已完成'}[step.status];
      const row = node('li', undefined, 'workshop-plan-step'); row.setAttribute('data-status', step.status);
      const icon = node('span', step.status === 'completed' ? '✓' : step.status === 'inProgress' ? '◉' : '○', 'workshop-plan-step-icon');
      icon.setAttribute('aria-hidden', 'true');
      const copy = node('div'); copy.append(node('span', step.step), node('small', status));
      row.append(icon, copy); list.append(row);
    }
    content.append(list); return content;
  }
  function drawPlanLayout() {
    const expanded = planNarrow.matches ? planDrawerOpen : planExpanded;
    $('workshop-editor').setAttribute('data-plan-expanded', String(expanded));
    $('workshop-editor').setAttribute('data-sidechat-open', String(sidechatOpen && expanded));
    $('workshop-editor').setAttribute('data-prototype-open', String(prototypeOpen && expanded));
    $('workshop-plan-body').hidden = !expanded || sidechatOpen || prototypeOpen;
    $('workshop-sidechat-body').hidden = !expanded || !sidechatOpen;
    $('workshop-prototype-body').hidden = !expanded || !prototypeOpen;
    $('workshop-plan-backdrop').hidden = !planNarrow.matches || !expanded;
    $('workshop-plan-toggle').setAttribute('aria-expanded', String(expanded && !sidechatOpen && !prototypeOpen));
    $('workshop-plan-toggle').setAttribute('aria-label', expanded && !sidechatOpen && !prototypeOpen ? '折叠执行计划' : '展开执行计划');
    $('workshop-sidechat-toggle').setAttribute('aria-expanded', String(expanded && sidechatOpen));
    $('workshop-sidechat-toggle').setAttribute('aria-label', expanded && sidechatOpen ? '折叠侧聊' : '展开侧聊');
    $('workshop-prototype-toggle').setAttribute('aria-expanded', String(expanded && prototypeOpen));
    $('workshop-prototype-toggle').setAttribute('aria-label', expanded && prototypeOpen ? '折叠原型预览' : '展开原型预览');
    fitPrototype();
    syncSidechatVisibility();
  }
  function drawExecutionPlan(view) {
    drawPrototype(view);
    drawPlanLayout();
    const entry = view ? executionPlan(view, mergedEntries(view)) : null;
    const identity = view ? key(view.computer, view.app.id, view.thread) + ':' + (view.operationInfo?.turnId || entry?.turnId || '') : '';
    const signature = JSON.stringify([identity, view?.historyLoaded, entry]);
    if (signature === planSignature) return;
    const body = $('workshop-plan-body'), scrollTop = identity === planIdentity ? body.scrollTop : 0;
    planSignature = signature; planIdentity = identity;
    $('workshop-plan-count').textContent = entry ? `${entry.plan.filter(step => step.status === 'completed').length}/${entry.plan.length}` : '';
    $('workshop-plan-summary').textContent = entry ? planSummary(entry) : '';
    $('workshop-plan-content').replaceChildren(entry ? planSteps(entry)
      : node('p', view ? (view.thread && !view.historyLoaded ? '正在读取执行计划…' : '当前轮次暂无执行计划') : '选择会话以查看执行计划', 'empty'));
    body.scrollTop = scrollTop;
  }
  $('workshop-plan-toggle').addEventListener('click', () => {
    if (sidechatOpen || prototypeOpen) { sidechatOpen = false; prototypeOpen = false; if (planNarrow.matches) planDrawerOpen = true; else planExpanded = true; }
    else if (planNarrow.matches) planDrawerOpen = !planDrawerOpen;
    else planExpanded = !planExpanded;
    drawPlanLayout();
  });
  $('workshop-sidechat-toggle').addEventListener('click', () => {
    const close = sidechatOpen && (planNarrow.matches ? planDrawerOpen : planExpanded);
    sidechatOpen = true;
    prototypeOpen = false;
    if (planNarrow.matches) planDrawerOpen = !close; else planExpanded = !close;
    drawPlanLayout();
  });
  function closePlanDrawer() {
    if (!planDrawerOpen) return;
    planDrawerOpen = false; drawPlanLayout(); $(prototypeOpen ? 'workshop-prototype-toggle' : sidechatOpen ? 'workshop-sidechat-toggle' : 'workshop-plan-toggle').focus();
  }
  $('workshop-plan-backdrop').addEventListener('click', closePlanDrawer);
  $('workshop-plan-panel').addEventListener('keydown', event => {
    if (event.key === 'Escape' && planDrawerOpen) { event.preventDefault(); closePlanDrawer(); }
  });
  planNarrow.addEventListener('change', () => { planDrawerOpen = false; drawPlanLayout(); });
  function artifactPath(value) {
    try { value = decodeURIComponent(value); } catch {}
    return value.replace(/\\\\/g, '\\').replace(/\\/g, '/').toLowerCase();
  }
  function artifactPlacement(view, entries) {
    const byEntry = new Map(), remaining = [], project = artifactPath(view.app.path || '').replace(/\/$/, '') + '/';
    const candidates = entries.filter(entry => entry.role === 'assistant' || entry.kind === 'fileChange').map(entry => {
      const references = [];
      for (const match of (entry.text || '').matchAll(/visualize(\{[^\r\n]*?\})/g)) {
        try { const ref = JSON.parse(match[1]); if (typeof ref.path === 'string') references.push(ref); } catch {}
      }
      return {entry, references, text:artifactPath(entry.text || '')};
    });
    for (const artifact of view.artifacts) {
      const path = artifactPath(artifact.path), paths = [path];
      if (path.startsWith(project)) paths.push(path.slice(project.length));
      if (/^[a-z]:\//.test(path)) paths.push('/' + path);
      const escaped = paths.map(value => value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
      const pattern = new RegExp('(^|[^\\p{L}\\p{N}_./:-])(?:' + escaped.join('|') + ')(?=$|[^\\p{L}\\p{N}_./-])', 'u');
      const referencesArtifact = ref => paths.includes(artifactPath(ref.path));
      const matches = candidates.filter(candidate => candidate.references.some(referencesArtifact) || pattern.test(candidate.text));
      const owner = matches.find(candidate => candidate.entry.role === 'assistant') || matches[0];
      const reference = owner?.references.find(referencesArtifact);
      const card = {artifact, title:typeof reference?.title === 'string' && reference.title.trim() ? reference.title : artifact.name};
      if (!owner) { remaining.push(card); continue; }
      if (!byEntry.has(owner.entry.id)) byEntry.set(owner.entry.id, []);
      byEntry.get(owner.entry.id).push(card);
    }
    return {byEntry, remaining};
  }
  function messageText(entry) {
    const source = entry.text || '';
    if (entry.role !== 'assistant') return source;
    const text = source.replace(/visualize[^]*(?:|$)/g, '');
    const tail = text.lastIndexOf('');
    return (tail >= 0 && 'visualize'.startsWith(text.slice(tail)) ? text.slice(0, tail) : text).trimEnd();
  }
  function completedTurnFooters(view, entries) {
    const turns = new Map(), nativeTurns = new Set(), replies = new Map(), footers = new Map();
    for (const entry of entries) {
      const turn = entry.turn;
      if (turn && turn.id === entry.turnId) {
        if (entry.kind === 'turn' || !nativeTurns.has(turn.id) && (turns.get(turn.id)?.state !== 'completed' || turn.state === 'completed')) turns.set(turn.id, turn);
        if (entry.kind === 'turn') nativeTurns.add(turn.id);
      }
      if (entry.role === 'assistant' && entry.kind !== 'imageGeneration' && entry.turnId && entry.text?.trim()) replies.set(entry.turnId, entry.id);
      else if (entry.turnId && ['commandExecution', 'fileChange'].includes(entry.kind)) replies.delete(entry.turnId);
    }
    for (const [turnId, replyId] of replies) {
      // Cached message snapshots must not finish a live round after an appended message.
      if (view.operationInfo?.turnId === turnId && running(view.state) && !nativeTurns.has(turnId)) continue;
      const turn = turns.get(turnId);
      if (turn?.state === 'completed') footers.set(replyId, turn);
    }
    return footers;
  }
  const validTurnTime = value => Number.isSafeInteger(value) && value > 0 && value <= 253402300799;
  function completionMetadata(turn) {
    const metadata = node('div', undefined, 'workshop-message-metadata');
    if (validTurnTime(turn.completedAt)) {
      const date = new Date(turn.completedAt * 1000), pad = value => String(value).padStart(2, '0');
      const day = `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
      const clock = `${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
      const timestamp = node('time', date.toDateString() === new Date().toDateString() ? clock : `${day} ${clock}`);
      timestamp.setAttribute('datetime', date.toISOString());
      timestamp.setAttribute('aria-label', `完成于 ${day} ${clock}`); timestamp.title = `${day} ${clock}`;
      metadata.append(timestamp);
    }
    let seconds = null;
    if (Number.isSafeInteger(turn.durationMs) && turn.durationMs >= 0) seconds = Math.floor(turn.durationMs / 1000);
    else if (validTurnTime(turn.startedAt) && validTurnTime(turn.completedAt) && turn.completedAt >= turn.startedAt) seconds = turn.completedAt - turn.startedAt;
    if (seconds !== null) {
      const elapsed = seconds >= 3600 ? `${Math.floor(seconds / 3600)} 小时 ${Math.floor(seconds / 60) % 60} 分 ${seconds % 60} 秒`
        : seconds >= 60 ? `${Math.floor(seconds / 60)} 分 ${seconds % 60} 秒` : `${seconds} 秒`;
      metadata.append(node('span', '耗时 ' + elapsed));
    }
    return metadata.children.length ? metadata : null;
  }
  function artifactCards(view, cards) {
    const group = node('div', undefined, 'workshop-artifact-cards');
    for (const {artifact, title} of cards) {
      const card = button('', () => openArtifact(view, artifact, title), 'workshop-artifact-card');
      card.setAttribute('aria-label', '预览原型：' + title);
      const icon = node('span', '▧', 'workshop-artifact-icon'), arrow = node('span', '↗', 'workshop-artifact-arrow');
      icon.setAttribute('aria-hidden', 'true'); arrow.setAttribute('aria-hidden', 'true');
      const copy = node('span', undefined, 'workshop-artifact-copy');
      copy.append(node('strong', title), node('small', '原型 · 点击预览'));
      card.append(icon, copy, arrow); group.append(card);
    }
    return group;
  }
  function executionRows(entries) {
    const rows = [];
    let group = null;
    for (const entry of entries) {
      if (entry.kind === 'turn') { group = null; continue; }
      if (entry.kind === 'plan' && Array.isArray(entry.plan) && !entry.plan.length) continue;
      if (['commandExecution', 'fileChange'].includes(entry.kind)) {
        if (!group || group.turnId !== entry.turnId) {
          group = {kind:'executionGroup', turnId:entry.turnId, items:[]}; rows.push(group);
        }
        group.items.push(entry);
      } else { group = null; rows.push(entry); }
    }
    return rows;
  }
  function executionGroup(view, items, openRecords, artifactsByEntry = null) {
    const message = node('article', undefined, 'workshop-message workshop-command-group');
    const group = node('div', undefined, 'workshop-command-list');
    message.append(node('div', '执行记录', 'workshop-role'));
    for (const item of items) {
      const record = node('div', undefined, 'workshop-tool-entry'), details = node('details');
      const first = (item.text || '工具执行').split('\n')[0];
      const summary = item.kind === 'commandExecution'
        ? first.replace(/^"([^"]+)"/, (_, executable) => executable.replace(/\\/g, '/').split('/').at(-1)) : first;
      details.open = openRecords.has(item.id);
      details.addEventListener('toggle', () => { if (details.open) openRecords.add(item.id); else openRecords.delete(item.id); });
      details.append(node('summary', summary), node('pre', item.text || '工具执行'));
      if (item.kind === 'fileChange' && item.truncated) details.append(node('small', '内容已截断'));
      record.append(details);
      if (artifactsByEntry?.has(item.id)) record.append(artifactCards(view, artifactsByEntry.get(item.id)));
      group.append(record);
    }
    message.append(group); return message;
  }
  function drawTranscript(view, keepBottom = true) {
    const target = $('workshop-transcript');
    const atBottom = target.scrollHeight - target.clientHeight - target.scrollTop < 100;
    const oldHeight = target.scrollHeight, oldTop = target.scrollTop;
    const entries = mergedEntries(view);
    const footers = completedTurnFooters(view, entries);
    const artifacts = artifactPlacement(view, entries);
    const rows = executionRows(entries);
    target.replaceChildren($('workshop-history-more'), ...rows.map(entry => {
      if (entry.kind === 'executionGroup') {
        view.openCommands ||= new Set();
        return executionGroup(view, entry.items, view.openCommands, artifacts.byEntry);
      }
      const message = node('article', undefined, 'workshop-message ' + (entry.role || 'notice'));
      message.append(node('div', entry.role === 'user' ? '你' : entry.role === 'assistant' ? 'Codex' : '执行记录', 'workshop-role'));
      if (entry.kind === 'plan' && entry.plan?.length) {
        const details = node('details'); view.openPlans ||= new Set(); details.open = view.openPlans.has(entry.id);
        details.addEventListener('toggle', () => { if (details.open) view.openPlans.add(entry.id); else view.openPlans.delete(entry.id); });
        details.append(node('summary', `执行计划 · ${entry.plan.filter(step => step.status === 'completed').length}/${entry.plan.length}`), planSteps(entry));
        message.append(details);
      } else if (['fileChange', 'plan'].includes(entry.kind)) {
        const details = node('details'); details.append(node('summary', (entry.text || '工具执行').split('\n')[0].slice(0, 110)), node('pre', entry.text)); message.append(details);
      } else {
        const source = messageText(entry), caption = source.match(/(?:^|\n)\[图片 × ([1-3])\]$/);
        const count = entry.role === 'user' ? Number(caption?.[1] || 0)
          : entry.kind === 'imageGeneration' && entry.state === 'completed' && caption ? 1 : 0;
        const text = count ? source.slice(0, caption.index) : source;
        if (text) {
          if (entry.role === 'assistant') {
            view.markdown ||= new Map();
            let rendered = view.markdown.get(entry.id);
            if (rendered?.text !== text) {
              rendered = {text, element:window.hakoWorkshopMarkdown.render(text)};
              view.markdown.set(entry.id, rendered);
            }
            message.append(rendered.element);
          } else message.append(node('div', text, 'workshop-message-text'));
        }
        if (count) {
          const images = node('div', undefined, 'workshop-message-images');
          for (let index = 0; index < count; index++) images.append(messageImage(view, entry, index));
          message.append(images);
        }
      }
      if (entry.truncated) message.append(node('small', '内容已截断'));
      for (const question of entry.questions || []) {
        message.append(node('p', question.title));
        for (const answer of question.options) message.append(button(answer, () => chooseAnswer(view, entry, answer)));
      }
      if (entry.questions?.length) message.append(button('补充回答', () => chooseAnswer(view, entry, '')));
      if (entry.kind === 'followup') {
        message.append(node('small', stateName(entry.state)));
        const followup = view.followups.find(item => item.id === entry.id);
        if (followup && ['queued', 'paused'].includes(followup.state)) {
          message.append(button('立即追加', () => mutateFollowup(view, followup, 'steer')),
            button('编辑', () => mutateFollowup(view, followup, 'update', entry.text.replace(/\n\[图片 × \d\]$/, ''))),
            button('取消', () => mutateFollowup(view, followup, 'cancel')));
        }
      }
      if (artifacts.byEntry.has(entry.id)) message.append(artifactCards(view, artifacts.byEntry.get(entry.id)));
      const turn = footers.get(entry.id), metadata = turn ? completionMetadata(turn) : null;
      if (metadata) message.append(metadata);
      return message;
    }));
    if (artifacts.remaining.length) {
      const files = node('article', undefined, 'workshop-message workshop-prototype-files');
      files.append(node('div', '会话原型', 'workshop-role'), artifactCards(view, artifacts.remaining)); target.append(files);
    }
    if (!entries.length) target.append(node('p', view.thread ? (view.historyLoaded ? '会话暂无消息。' : '正在读取历史消息…') : '写下第一条消息，开始这个项目的新会话。', 'empty'));
    if (keepBottom && atBottom) target.scrollTop = target.scrollHeight;
    if (!keepBottom) target.scrollTop = oldTop + target.scrollHeight - oldHeight;
    $('workshop-history-more').hidden = !view.historyCursor;
    drawExecutionPlan(view);
  }
  function chooseAnswer(view, entry, text) {
    if (!current(view)) return;
    view.questionId = entry.questionId || entry.id;
    $('workshop-message').value = text; saveDraft(); $('workshop-message').focus();
    $('workshop-send-status').textContent = '此消息将作为所选问题的回答发送。';
  }
  function drawAttachments(view) {
    $('workshop-attachments').replaceChildren(...view.attachments.map(file => {
      const wrapper = node('div', undefined, 'workshop-attachment'), img = node('img'); img.src = file.url; img.alt = file.name;
      const remove = button('×', () => { if (view.sending || view.pending) return; view.attachments = view.attachments.filter(item => item !== file); URL.revokeObjectURL(file.url); drawAttachments(view); });
      remove.setAttribute('aria-label', '移除 ' + file.name); wrapper.append(img, remove); return wrapper;
    }));
  }
  function drawControls(view) {
    selectSidechat(view);
    drawWorktree(view);
    $('workshop-state').textContent = view ? (!online() ? '执行电脑已离线，任务结果需重新连接后核对。' : stateName(view.state)) : '选择在线电脑和项目，打开会话或开始新的任务。';
    $('workshop-archive').hidden = !view?.thread;
    $('workshop-more-toggle').setAttribute('aria-disabled', String(!view));
    $('workshop-archive').textContent = view?.archived ? '恢复会话' : '归档';
    $('workshop-archive').disabled = !!view?.sending || !!view?.pending || running(view?.state);
    $('workshop-stop').hidden = !view?.operation || !running(view?.state);
    $('workshop-stop').disabled = !online();
    $('workshop-send').textContent = running(view?.state) ? (globalDefaults().delivery === 'steer' ? '追加发送 ↑' : '排队发送 ↑') : '发送 ↑';
    $('workshop-send').disabled = !online() || !!view?.sending || !!view?.preparing || !!view?.pending || !!view?.archived || (!!view && !view.historyLoaded && !!view.thread);
    $('workshop-attach').disabled = !online() || !!view?.sending || !!view?.preparing || !!view?.pending || !!view?.archived;
    $('workshop-message').readOnly = !!view?.pending;
    $('workshop-retry').hidden = !view?.pending || !!view?.sending;
    $('workshop-session-name').disabled = !!view?.thread;
    $('workshop-system-prompt').disabled = !!view?.thread;
  }
  function drawConversation() {
    const view = selected;
    window.hakoWorkshopCommands?.select(view, call);
    $('workshop-compose').hidden = !view;
    $('workshop-title').textContent = view?.title || '从一个项目开始';
    $('workshop-project-name').textContent = view?.app.name || 'CODE WORKSHOP';
    drawControls(view);
    if (!view) {
      planDrawerOpen = false; drawExecutionPlan(null);
      approvalSignature = '';
      $('workshop-transcript').replaceChildren($('workshop-history-more'));
      for (const id of ['workshop-approvals', 'workshop-attachments']) $(id).replaceChildren();
      $('workshop-transcript').append(node('p', '选择左侧项目，打开会话或开始新的任务。', 'empty'));
      $('workshop-history-more').hidden = true; $('workshop-message').value = ''; error(''); return;
    }
    $('workshop-message').value = view.draft; $('workshop-permission').value = view.permission;
    $('workshop-session-name').value = view.name; $('workshop-system-prompt').value = view.prompt;
    $('workshop-send-status').textContent = view.pending ? '发送结果待确认，输入已保留。重试会沿用原请求 ID。' : '';
    drawModelOptions(); drawTranscript(view); drawAttachments(view); drawApprovals(view);
  }
  function applyPage(view, page) {
    if (!Number.isSafeInteger(page.cursor) || page.cursor < view.cursor) return false;
    const progressChanged = page.cursor > view.cursor || page.operation.state !== view.state;
    // Cursor advancement and event application happen together. A reconnect
    // starts at the last applied byte, never at an EventSource retry URL.
    if (page.cursor > view.cursor) for (const entry of page.events) {
      const previous = view.live.get(entry.id);
      if (entry.kind === 'delta') view.live.set(entry.id, preserveItemTiming({...entry, kind:'item', text:(previous?.text || '') + entry.text}, previous));
      else view.live.set(entry.id, preserveItemTiming(entry, previous));
    }
    view.cursor = page.cursor;
    const previousState = view.state;
    view.operationInfo = page.operation;
    view.state = page.operation.state; view.approvals = page.approvals; view.artifacts = page.artifacts; view.followups = page.followups;
    if (progressChanged && localCatalog.has(view)) localCatalog.get(view).updatedAt = Math.floor(Date.now() / 1000);
    const boundThread = bindConversationThread(view,page.operation.threadId);
    if (boundThread) {
      view.historyLoaded = true;
      if (view.title === '新会话') view.title = view.name || view.pending?.draft?.slice(0, 80) || '新会话';
    }
    if (current(view)) {
      const read = view.state === 'completed' && (view.latestCompletionId = page.operation.turnId) && markRead(view, view.latestCompletionId);
      $('workshop-title').textContent = view.title;
      drawControls(view); drawTranscript(view); drawApprovals(view);
      if (previousState !== view.state || read || boundThread) drawProjects();
      if (page.operation.message) error(page.operation.message);
    }
    return true;
  }
  function startStream(view) {
    if (!current(view) || !view.operation || document.hidden || stream) return;
    const generation = streamVersion, operation = view.operation;
    const source = window.hakoWorkshopConnection.watch(view.computer, operation, view.cursor);
    stream = source;
    const disconnected = message => {
      if (!current(view) || stream !== source || generation !== streamVersion || operation !== view.operation) return;
      source.close(); stream = null;
      view.connectionIssue = message;
      error(message);
      if (document.hidden) return;
      $('workshop-state').textContent = '连接中断，正在重新核对任务进度…';
      reconnect = setTimeout(async () => {
        reconnect = null;
        if (!current(view) || generation !== streamVersion || operation !== view.operation || document.hidden) return;
        try {
          await refreshComputers();
          if (!current(view) || generation !== streamVersion || operation !== view.operation || document.hidden) return;
          if (online() && await readOperation(view) && current(view) && generation === streamVersion && operation === view.operation) connectionRecovered(view);
        } catch (e) {
          if (current(view) && generation === streamVersion && operation === view.operation) {
            view.connectionIssue = e.message; error(e.message);
          }
        }
        if (current(view) && generation === streamVersion && online()) startStream(view);
      }, 3000);
    };
    source.onmessage = event => {
      if (!current(view) || stream !== source || operation !== view.operation) return;
      try {
        const frame = JSON.parse(event.data);
        if (frame.kind === 'failure') {
          if (['workshop_disconnected', 'computer_offline', 'workshop_timeout', 'stream_overflow', 'workshop_busy'].includes(frame.error?.code)) {
            disconnected(frame.error.message); return;
          }
          throw new Error(frame.error?.message || '工坊事件读取失败。');
        }
        const wasRunning = running(view.state);
        if (applyPage(view, frame.result)) connectionRecovered(view);
        if (wasRunning && !running(view.state)) { void loadHistory(view); void refreshCatalog(); }
      } catch (e) { error(e.message); source.close(); stream = null; }
    };
    source.onerror = () => disconnected('连接中断，正在重新核对任务进度…');
  }
  function drawApprovals(view) {
    const signature = JSON.stringify([view.computer, view.app.id, view.thread, view.approvals]);
    if (signature === approvalSignature) return;
    approvalSignature = signature;
    $('workshop-approvals').replaceChildren(...view.approvals.map(approval => {
      const form = node('form', undefined, 'workshop-approval');
      form.append(node('strong', approval.kind === 'question' ? 'Codex 需要补充信息' : '等待你的批准'), node('p', approval.detail));
      const answers = new Map();
      for (const question of approval.questions || []) {
        const label = node('label', question.question), input = node('input'); input.required = true; input.maxLength = 2000;
        label.append(input); form.append(label); answers.set(question.id, input);
        for (const value of question.options) form.append(button(value, () => { input.value = value; }));
      }
      const send = async decision => {
        await call(view.computer, 'approval.reply', {operationId:view.operation, approvalId:approval.id, ...(approval.kind === 'question' ? {answers:Object.fromEntries([...answers].map(([id, input]) => [id, input.value]))} : {decision})}, false);
        if (current(view)) await readOperation(view);
      };
      if (approval.kind === 'question') {
        const submit = node('button', '提交回答', 'primary'); submit.type = 'submit'; form.append(submit);
        form.addEventListener('submit', async event => { event.preventDefault(); submit.disabled = true; try { await send(); } catch (e) { if (current(view)) error(e.message); } finally { submit.disabled = false; } });
      } else form.append(button('允许本次', () => send('accept'), 'primary'), button('拒绝', () => send('decline')));
      return form;
    }));
  }
  async function readOperation(view) {
    const operation = view.operation;
    const page = await call(view.computer, 'operation.read', {operationId:operation, cursor:view.cursor});
    return view.operation === operation && applyPage(view, page);
  }
  async function mutateFollowup(view, followup, command, text) {
    if (command === 'update') {
      text = await window.hakoDialogs.prompt('修改后会更新这条排队消息。', {title:'编辑排队消息',inputLabel:'消息内容',value:text,maxLength:4000,confirmLabel:'保存修改'});
      if (text === null) return;
      if (text.length > 4000) throw new Error('消息最多 4000 字符。');
    }
    await call(view.computer, 'message.' + command, {operationId:view.operation, messageId:followup.id, revision:followup.revision, requestId:crypto.randomUUID(), ...(command === 'update' ? {message:text} : {})}, false);
    await readOperation(view);
  }
  async function upload(view, file) {
    return window.hakoWorkshopConnection.upload(view.computer, file);
  }
  async function sendMessage(retry = false) {
    const view = selected;
    if (!view || view.sending || view.preparing || view.archived) return;
    saveDraft(); error('');
    if (!retry && view.pending) return;
    if (!view.pending) {
      if (!view.draft.trim() && !view.attachments.length) return;
      const queue = running(view.state) && !!view.operation;
      view.pending = {method:queue ? 'message.queue' : 'turn.start', requestId:crypto.randomUUID(), draft:view.draft,
        attachments:[...view.attachments], questionId:view.questionId, autoSteer:queue && globalDefaults().delivery === 'steer', steerRequestId:crypto.randomUUID(), params:queue ? {operationId:view.operation} : {
          applicationId:view.app.id, ...(view.thread ? {threadId:view.thread} : {name:view.name, ...(view.worktreeId ? {worktreeId:view.worktreeId} : {}), ...(view.prompt ? {systemPrompt:view.prompt} : {})}),
          model:view.model, permission:view.permission, serviceTier:view.tier}, effort:view.effort};
    }
    const pending = view.pending;
    view.sending = true; drawControls(view);
    $('workshop-send-status').textContent = '正在提交到执行电脑…';
    try {
      // Retrying uses the same upload and send IDs. Never resend automatically
      // after an uncertain write or switch to another computer.
      const imageIds = [];
      for (const file of pending.attachments) imageIds.push(await upload(view, file));
      const result = pending.queueResult || await call(view.computer, pending.method, {...pending.params, requestId:pending.requestId,
        message:pending.draft, imageIds, ...(pending.questionId ? {questionId:pending.questionId} : {}), ...(pending.effort ? {reasoningEffort:pending.effort} : {})}, false);
      let queuedNotice = '';
      if (pending.autoSteer) {
        if (!result.id || !Number.isInteger(result.revision)) throw new Error('排队结果不完整，请先核对消息状态。');
        pending.queueResult = result;
        try {
          const steered = await call(view.computer, 'message.steer', {operationId:pending.params.operationId, messageId:result.id, revision:result.revision, requestId:pending.steerRequestId}, false);
          if (!['steered','starting'].includes(steered.state)) throw new Error('追加结果待确认，请核对消息状态。');
          queuedNotice = '';
        } catch (e) {
          if (!['codex_turn_finished','codex_message_changed','codex_busy','codex_mode_conflict'].includes(e.cause)) throw e;
          queuedNotice = '消息已接收，未能自动追加：' + e.message;
        }
      }
      if (pending.method === 'turn.start') {
        view.operation = result.id; view.operationInfo = result; view.cursor = 0; view.live.clear(); view.state = result.state; view.historyLoaded = true;
        if (result.threadId) {
          bindConversationThread(view,result.threadId);
        } else if (!view.thread) {
          conversations.delete(key(view.computer,view.app.id,view.draftId)); view.draftId = 'operation:' + result.id;
          conversations.set(key(view.computer,view.app.id,view.draftId),view);
        }
        if (view.title === '新会话') view.title = view.name || pending.draft.slice(0, 80) || '图片任务';
      }
      rememberAcceptedSession(view,pending.method === 'turn.start');
      view.pending = null; view.questionId = '';
      if (view.draft === pending.draft) view.draft = '';
      view.attachments = view.attachments.filter(file => !pending.attachments.includes(file));
      for (const file of pending.attachments) URL.revokeObjectURL(file.url);
      if (enabled && view.computer === computer) drawProjects();
      if (current(view)) {
        $('workshop-title').textContent = view.title;
        $('workshop-message').value = view.draft; drawAttachments(view);
        $('workshop-send-status').textContent = pending.method === 'message.queue' ? queuedNotice : '';
        stopStream(); startStream(view);
      }
      void refreshCatalog();
    } catch (e) {
      const rejected = ['invalid_params','codex_application_missing','codex_workspace_invalid','codex_busy','codex_image_missing','codex_image_invalid','codex_queue_full'].includes(e.cause);
      if (rejected && !pending.queueResult) view.pending = null;
      if (current(view)) { error(e.message); $('workshop-send-status').textContent = rejected && !pending.queueResult ? '电脑未接受本次消息，输入和附件已保留，可修改后重新发送。' : '发送结果待确认，输入和附件已保留；重试沿用原请求 ID。'; }
    } finally { view.sending = false; if (current(view)) { drawControls(view); drawExecutionPlan(view); drawProjects(); } }
  }
  async function prepareImage(file) {
    if (file.size > 30 * 1024 * 1024) throw new Error('原图不能超过 30 MB。');
    const bitmap = await createImageBitmap(file);
    try {
      const ratio = Math.min(1, 2048 / Math.max(bitmap.width, bitmap.height));
      const canvas = document.createElement('canvas'); canvas.width = Math.max(1, Math.round(bitmap.width * ratio)); canvas.height = Math.max(1, Math.round(bitmap.height * ratio));
      const context = canvas.getContext('2d'); context.fillStyle = '#ffffff'; context.fillRect(0, 0, canvas.width, canvas.height); context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
      let blob;
      for (const quality of [0.85, 0.7, 0.5, 0.3]) {
        blob = await new Promise(resolve => canvas.toBlob(resolve, 'image/jpeg', quality));
        if (blob && blob.size <= 2_000_000) break;
      }
      if (!blob || blob.size > 2_000_000) throw new Error('图片压缩后仍超过 2 MB。');
      return {id:crypto.randomUUID(), name:file.name || '粘贴的图片', blob, url:URL.createObjectURL(blob)};
    } finally { bitmap.close(); }
  }
  async function readFile(view, method, params, maximum) {
    let offset = 0, revision = '', total = null;
    const parts = [];
    do {
      const page = await call(view.computer, method, {...params, offset, ...(revision ? {revision} : {})});
      if (page.offset !== offset || !Number.isInteger(page.total) || page.total < 0 || page.total > maximum || !/^[0-9a-f]{64}$/.test(page.revision) ||
        (revision && revision !== page.revision) || (total !== null && total !== page.total)) throw new Error('文件校验失败，请重新打开。');
      revision = page.revision; total = page.total;
      const bytes = Uint8Array.from(atob(page.content), char => char.charCodeAt(0));
      if (page.nextOffset !== offset + bytes.length || page.nextOffset > total || (page.nextOffset === offset && offset !== total)) throw new Error('文件分块未前进。');
      parts.push(bytes); offset = page.nextOffset;
    } while (offset < total);
    const blob = new Blob(parts), hash = [...new Uint8Array(await crypto.subtle.digest('SHA-256', await blob.arrayBuffer()))].map(value => value.toString(16).padStart(2, '0')).join('');
    if (hash !== revision) throw new Error('文件摘要不匹配，请重新打开。');
    return blob;
  }
  const prototypeCurrent = view => current(view) && !$('workshop-page').hidden;
  function cancelPrototypeChoice() {
    const pending = prototypeChoice;
    prototypeChoice = null;
    $('workshop-prototype-type-dialog').close();
    pending?.resolve(null);
  }
  function choosePrototypeType(view, title) {
    cancelPrototypeChoice();
    $('workshop-prototype-type-name').textContent = title;
    $('workshop-prototype-type-dialog').showModal();
    return new Promise(resolve => { prototypeChoice = {view, resolve}; });
  }
  for (const type of ['mobile', 'desktop']) $('workshop-prototype-type-' + type).addEventListener('click', () => {
    const pending = prototypeChoice; prototypeChoice = null;
    $('workshop-prototype-type-dialog').close(); pending?.resolve(type);
  });
  $('workshop-prototype-type-cancel').addEventListener('click', cancelPrototypeChoice);
  $('workshop-prototype-type-dialog').addEventListener('cancel', event => { event.preventDefault(); cancelPrototypeChoice(); });
  $('workshop-prototype-type-dialog').addEventListener('close', () => { if (prototypeChoice) cancelPrototypeChoice(); });
  function fitPrototype() {
    const stage = $('workshop-prototype-stage'), width = stage.clientWidth, height = stage.clientHeight;
    if (!width || !height || stage.hidden) return;
    const scale = Math.max(0.1, Math.min(1, (width - 32) / 414, (height - 32) / 868));
    $('workshop-prototype-fit').style.width = 414 * scale + 'px';
    $('workshop-prototype-fit').style.height = 868 * scale + 'px';
    $('workshop-prototype-phone').style.transform = `scale(${scale})`;
  }
  new ResizeObserver(fitPrototype).observe($('workshop-prototype-stage'));
  function drawPrototype(view) {
    if (prototypeChoice && view !== prototypeChoice.view) cancelPrototypeChoice();
    const record = view?.prototype, frame = $('workshop-prototype-frame');
    $('workshop-prototype-name').textContent = record?.title || '原型预览';
    $('workshop-prototype-status').textContent = record?.status || (view ? '点击会话中的原型，在这里查看手机预览。' : '选择会话以查看原型。');
    $('workshop-prototype-device').value = record?.type || '';
    $('workshop-prototype-device').disabled = !record?.url;
    $('workshop-prototype-refresh').disabled = !record || record.loading;
    $('workshop-prototype-stage').hidden = !record?.url || record.type !== 'mobile';
    $('workshop-prototype-desktop').hidden = !record?.desktopURL || record.type !== 'desktop';
    if (record?.desktopURL) $('workshop-prototype-desktop-link').href = record.desktopURL;
    else $('workshop-prototype-desktop-link').removeAttribute('href');
    const url = record?.type === 'mobile' ? record.url : null;
    if (frame.prototypeURL !== url) {
      frame.prototypeURL = url;
      if (url) frame.src = url; else frame.removeAttribute('src');
    }
    fitPrototype();
  }
  function revealPrototype() {
    prototypeOpen = true; sidechatOpen = false;
    if (planNarrow.matches) planDrawerOpen = true; else planExpanded = true;
    drawPlanLayout();
  }
  $('workshop-prototype-toggle').addEventListener('click', () => {
    const close = prototypeOpen && (planNarrow.matches ? planDrawerOpen : planExpanded);
    prototypeOpen = true; sidechatOpen = false;
    if (planNarrow.matches) planDrawerOpen = !close; else planExpanded = !close;
    drawPrototype(selected); drawPlanLayout();
  });
  function openDesktopPrototype(record) {
    window.open(record.desktopURL, '_blank', 'noopener,noreferrer');
  }
  $('workshop-prototype-device').addEventListener('change', () => {
    const record = selected?.prototype, type = $('workshop-prototype-device').value;
    if (!record?.url || !['mobile', 'desktop'].includes(type)) return;
    record.type = type; record.status = type === 'mobile' ? 'iPhone 14 · 390 × 844' : '桌面原型 · 在独立标签页查看';
    selected.prototypeChoices.set(record.artifact.id, type);
    drawPrototype(selected);
    if (type === 'desktop') openDesktopPrototype(record);
  });
  $('workshop-prototype-refresh').addEventListener('click', () => {
    const record = selected?.prototype;
    if (record) void openArtifact(selected, record.artifact, record.title, true);
  });
  function revokePrototype(record) {
    if (record?.url) URL.revokeObjectURL(record.url);
    if (record?.desktopURL) URL.revokeObjectURL(record.desktopURL);
  }
  async function openArtifact(view, artifact, title, refresh = false) {
    if (!prototypeCurrent(view)) return;
    const request = ++prototypeRequest;
    cancelPrototypeChoice();
    view.prototypeRecords ||= new Map(); view.prototypeChoices ||= new Map();
    const cached = view.prototypeRecords.get(artifact.id);
    if (cached && !refresh) {
      view.prototype = cached; revealPrototype(); drawPrototype(view);
      if (cached.type === 'desktop') openDesktopPrototype(cached);
      return;
    }
    const record = {artifact, title, loading:true, status:'正在读取原型…'};
    view.prototype = record; revealPrototype(); drawPrototype(view);
    try {
      const blob = await window.hakoWorkshopConnection.artifact(view.computer, view.thread, artifact.id), html = await blob.text();
      if (!prototypeCurrent(view) || request !== prototypeRequest) return;
      let type = view.prototypeChoices.get(artifact.id) || window.hakoWorkshopPrototype.device(html);
      if (type === 'unknown') {
        record.status = '请选择原型的显示方式。'; drawPrototype(view);
        type = await choosePrototypeType(view, title);
        if (type && prototypeCurrent(view) && request === prototypeRequest) view.prototypeChoices.set(artifact.id, type);
      }
      if (!prototypeCurrent(view) || request !== prototypeRequest) return;
      if (!type) { record.status = '已取消打开原型。'; return; }
      record.type = type;
      record.url = URL.createObjectURL(new Blob([window.hakoWorkshopPrototype.isolatedHTML(html)], {type:'text/html'}));
      record.desktopURL = URL.createObjectURL(new Blob([window.hakoWorkshopPrototype.desktopHTML(html, title)], {type:'text/html'}));
      record.status = type === 'mobile' ? 'iPhone 14 · 390 × 844' : '桌面原型 · 在独立标签页查看';
      revokePrototype(cached); view.prototypeRecords.set(artifact.id, record);
      if (type === 'desktop') openDesktopPrototype(record);
    } catch (failure) {
      if (prototypeCurrent(view) && request === prototypeRequest) record.status = '无法打开原型：' + failure.message;
    } finally {
      record.loading = false;
      if (prototypeCurrent(view) && request === prototypeRequest) drawPrototype(view);
    }
  }
  function messageImage(view, entry, index) {
    const id = JSON.stringify([view.thread, entry.id, index]);
    if (view.images.has(id)) return view.images.get(id).tile;
    const image = node('img'), status = node('span', '正在加载图片…');
    image.alt = (entry.role === 'user' ? '消息图片 ' : '生成图片 ') + (index + 1); image.hidden = true;
    const item = {url:null, tile:null};
    const tile = node('button', undefined, 'workshop-message-image'); tile.type = 'button';
    tile.addEventListener('click', () => {
      if (!item.url) return tile.loadImage();
      if (!current(view)) return;
      if (previewURL) URL.revokeObjectURL(previewURL); previewURL = null;
      $('workshop-preview-title').textContent = image.alt;
      $('workshop-preview-frame').src = item.url; $('workshop-preview-dialog').showModal();
    });
    tile.setAttribute('aria-label', '查看' + image.alt); tile.disabled = true;
    tile.append(image, status); item.tile = tile; view.images.set(id, item);
    const failed = message => {
      if (item.url) URL.revokeObjectURL(item.url); item.url = null;
      image.removeAttribute('src'); image.hidden = true; status.hidden = false;
      status.textContent = '图片加载失败，点击重试'; tile.title = message; tile.disabled = false;
    };
    tile.loadImage = async () => {
      if (!enabled || !csrf) return;
      const generation = epoch;
      tile.disabled = true; tile.title = ''; status.textContent = '正在加载图片…';
      try {
        const blob = await readFile(view, 'image.read', {threadId:view.thread, messageId:entry.id, index}, 8 * 1024 * 1024);
        if (!enabled || generation !== epoch) return;
        item.url = URL.createObjectURL(new Blob([blob], {type:'image/jpeg'})); image.src = item.url;
      } catch (e) { if (enabled && generation === epoch) failed(e.message); }
    };
    image.addEventListener('load', () => {
      const target = $('workshop-transcript'), atBottom = target.scrollHeight - target.clientHeight - target.scrollTop < 100;
      image.hidden = false; status.hidden = true; tile.disabled = false;
      if (current(view) && atBottom) target.scrollTop = target.scrollHeight;
    });
    image.addEventListener('error', () => failed('图片无法显示，请重试。'));
    imageObserver.observe(tile);
    return tile;
  }
  async function refreshAll(passive = true) {
    const generation = epoch, selectionVersion = catalogVersion;
    try {
      await refreshComputers();
      if (!enabled || generation !== epoch || selectionVersion !== catalogVersion || !online()) return;
      await refreshCatalog(false, passive);
      if (!models.length) void loadModels();
      if (selected?.thread) await loadHistory(selected);
      if (selected?.operation) startStream(selected);
      drawControls(selected);
    } catch (e) {
      if (enabled && generation === epoch && selectionVersion === catalogVersion) {
        computers = computers.map(item => ({...item, online:false}));
        stopStream(); drawProjects(); drawControls(selected); error(e.message);
        $('workshop-catalog-status').textContent = '无法连接执行电脑，请检查连接设置。';
      }
    }
  }
  const sideParents = new Map();
  let sideParent = null, sideSource = null, sideReconnect = null, sideVersion = 0, sideWasVisible = false;
  const sideVisible = () => !!sideParent && current(sideParent.view) && sidechatOpen && (planNarrow.matches ? planDrawerOpen : planExpanded) && !document.hidden;
  const sideCurrent = child => sideVisible() && sideParent.child === child;
  function sideStorage(state) { return 'hako.workshop.sidechats.v1:' + state.id; }
  function saveSide(state) {
    const value = JSON.stringify({selected:state.child?.thread || 'new', children:[...new Set(state.children.values())].map(child => ({
      thread:child.thread, title:child.title, draft:child.draft, pending:child.pending, operation:child.operation, state:child.state}))});
    if (value !== state.savedJSON) { localStorage.setItem(sideStorage(state),value); state.savedJSON = value; }
  }
  function sideChild(state, session = {}) {
    const id = session.id || session.thread || 'new';
    if (!state.children.has(id)) state.children.set(id, {owner:state, thread:session.id || session.thread || '', title:session.title || '新侧聊',
      draft:session.draft || '', pending:session.pending || null, operation:session.operationId || session.operation || '', state:session.state || 'idle',
      history:[], live:new Map(), approvals:[], cursor:0, historyCursor:null, historyLoaded:false, loading:false, sending:false, syncing:false, resumed:false, error:'', openRecords:new Set()});
    const child = state.children.get(id);
    if (session.title) child.title = session.title;
    if (session.operationId && !child.pending && child.operation !== session.operationId) { child.operation = session.operationId; child.cursor = 0; child.resumed = false; }
    return child;
  }
  function selectSidechat(view) {
    const id = view?.thread ? JSON.stringify([view.computer, view.app.id, view.thread]) : '';
    if (sideParent?.id !== id) {
      stopSideStream(); sideWasVisible = false;
      $('workshop-sidechat-transcript').sideSignature = null;
      $('workshop-sidechat-transcript').replaceChildren(node('p','选择主会话后开始侧聊。','empty'));
      sideParent = null;
      if (id) {
        if (!sideParents.has(id)) {
          const state = {id, view, children:new Map(), sessions:[], cursor:null, cursors:new Set(), loaded:false, loading:false, error:'', child:null, invalid:false};
          sideParents.set(id, state);
          try {
            const saved = JSON.parse(localStorage.getItem(sideStorage(state)) || '{}');
            for (const item of saved.children || []) sideChild(state, item);
            state.child = state.children.get(saved.selected || 'new') || null;
          } catch { state.error = '无法读取本地侧聊草稿，请检查浏览器存储。'; state.invalid = true; }
        }
        sideParent = sideParents.get(id);
        if (sideParent.child) sideParent.child.resumed = false;
      }
      $('workshop-sidechat-message').value = sideParent?.child?.draft || '';
    }
    if (sideParent) sideParent.view = view;
    drawSidechat(); syncSidechatVisibility();
  }
  function stopSideStream() {
    sideVersion++; sideSource?.close(); sideSource = null; clearTimeout(sideReconnect); sideReconnect = null;
  }
  function resetSidechats() { stopSideStream(); sideParents.clear(); sideParent = null; sideWasVisible = false; $('workshop-sidechat-message').value = ''; $('workshop-sidechat-transcript').replaceChildren(); drawSidechat(); }
  function syncSidechatVisibility() {
    const visible = sideVisible();
    if (!visible) {
      if (sideWasVisible && sideParent?.child) sideParent.child.resumed = false;
      if (sideWasVisible || sideSource || sideReconnect) stopSideStream();
      sideWasVisible = false; return;
    }
    sideWasVisible = true;
    drawSidechat();
    if (!sideParent.loaded && !sideParent.loading && !sideParent.invalid) void loadSideList(sideParent);
    const child = sideParent.child;
    if (child && !child.resumed && !child.syncing) void resumeSide(child);
  }
  async function loadSideList(state, more = false) {
    if (state.loading || state.invalid || !current(state.view) || !online()) return;
    if (more && !state.cursor) return;
    state.loading = true; state.error = ''; drawSidechat();
    const generation = epoch, cursor = more ? state.cursor : null;
    try {
      const result = await call(state.view.computer, 'sidechat.list', {applicationId:state.view.app.id, threadId:state.view.thread, ...(cursor ? {cursor} : {})});
      if (generation !== epoch) return;
      if (more && result.nextCursor && (result.nextCursor === cursor || state.cursors.has(result.nextCursor))) throw new Error('侧聊列表游标未前进，请刷新后重试。');
      if (!more) state.cursors.clear();
      if (cursor) state.cursors.add(cursor);
      const sessions = result.sessions.filter(item => item.parentThreadId === state.view.thread);
      state.sessions = more ? [...new Map([...state.sessions, ...sessions].map(item => [item.id,item])).values()] : sessions;
      state.cursor = result.nextCursor; state.loaded = true;
      for (const session of sessions) sideChild(state, session);
      if (!state.child) chooseSideChild(state, sessions.length ? state.children.get(sessions[0].id) : sideChild(state));
    } catch (e) { if (generation === epoch) { state.error = e.message; state.loaded = true; } }
    finally { state.loading = false; if (state === sideParent) { drawSidechat(); syncSidechatVisibility(); } }
  }
  function chooseSideChild(state, child) {
    if (state === sideParent) stopSideStream();
    state.child = child; child.resumed = false;
    if (state === sideParent) { $('workshop-sidechat-message').value = child.draft; $('workshop-sidechat-transcript').scrollTop = 0; }
    try { saveSide(state); } catch { child.error = '无法保存侧聊草稿，请检查浏览器存储空间或权限。'; }
    if (state === sideParent) { drawSidechat(); syncSidechatVisibility(); }
  }
  function drawSidechat() {
    const state = sideParent, child = state?.child, view = state?.view;
    $('workshop-sidechat-parent').textContent = view ? '主会话 · ' + stateName(view.state) + ' · 独立只读讨论' : '主会话发送首条消息后即可侧聊';
    const items = state ? [...state.children.values()].filter(item => state.sessions.some(session => session.id === item.thread) || item === child || !item.thread || item.pending || item.operation) : [];
    const menu = items.map(item => ({id:item.thread || 'new', name:item.title + (running(item.state) ? ' · ' + stateName(item.state) : '')}));
    const picker = $('workshop-sidechat-session'), menuSignature = JSON.stringify([menu,child?.thread]);
    if (picker.sideSignature !== menuSignature) { options('workshop-sidechat-session',menu,child?.thread || 'new',''); picker.sideSignature = menuSignature; }
    $('workshop-sidechat-session').disabled = !items.length;
    $('workshop-sidechat-new').disabled = !state || state.invalid || !online() || !![...state.children.values()].find(item => !item.thread && (item.operation || item.pending || item.sending));
    $('workshop-sidechat-refresh').disabled = !state || state.loading || !online();
    $('workshop-sidechat-list-more').hidden = !state?.cursor;
    $('workshop-sidechat-list-more').disabled = !!state?.loading;
    const problem = child?.error || state?.error || '';
    $('workshop-sidechat-error').textContent = problem; $('workshop-sidechat-error').hidden = !problem;
    $('workshop-sidechat-compose').hidden = !child;
    $('workshop-sidechat-state').textContent = child ? child.pending ? '发送结果待确认' : stateName(child.state) : state?.loading ? '正在读取侧聊…' : '';
    $('workshop-sidechat-message').readOnly = !!child?.pending || !!child?.sending;
    $('workshop-sidechat-send').disabled = !child || !online() || state.invalid || child.sending || !!child.pending || child.syncing || !!child.thread && !child.historyLoaded;
    $('workshop-sidechat-send').textContent = running(child?.state) ? (globalDefaults().delivery === 'steer' ? '追加发送 ↑' : '排队发送 ↑') : '发送 ↑';
    $('workshop-sidechat-stop').hidden = !child?.operation || !running(child?.state);
    $('workshop-sidechat-stop').disabled = !online() || !!child?.stopping;
    $('workshop-sidechat-retry').hidden = !child?.pending;
    $('workshop-sidechat-retry').disabled = !online() || !!child?.sending || !!child?.syncing;
    drawSideApprovals(child);
    if (!sideVisible()) return;
    const target = $('workshop-sidechat-transcript'), atBottom = target.scrollHeight - target.clientHeight - target.scrollTop < 100;
    const entries = child ? mergedEntries(child) : [], footers = child ? completedTurnFooters(child, entries) : new Map();
    const signature = JSON.stringify([child?.thread, child?.historyLoaded, child?.historyCursor, entries]);
    if (target.sideSignature === signature) return;
    target.sideSignature = signature;
    const rows = [];
    if (child?.historyCursor) rows.push(button(child.loading ? '正在读取…' : '加载更早消息', () => loadSideHistory(child, true)));
    for (const entry of executionRows(entries)) {
      if (entry.kind === 'executionGroup') { rows.push(executionGroup(child, entry.items, child.openRecords)); continue; }
      const row = node('article', undefined, 'workshop-message ' + (entry.role || 'notice'));
      row.append(node('div', entry.role === 'user' ? '你' : entry.role === 'assistant' ? 'Codex' : '执行记录', 'workshop-role'));
      if (['commandExecution','fileChange','plan'].includes(entry.kind)) {
        const details = node('details'); details.open = child.openRecords.has(entry.id);
        details.addEventListener('toggle', () => { if (details.open) child.openRecords.add(entry.id); else child.openRecords.delete(entry.id); });
        details.append(node('summary', (entry.text || '工具记录').split('\n')[0].slice(0,110)), node('pre',entry.text || '')); row.append(details);
      } else {
        const text = messageText(entry);
        if (entry.role === 'assistant' && entry.kind === 'item') {
          child.markdown ||= new Map();
          let rendered = child.markdown.get(entry.id);
          if (!rendered || rendered.text !== text) { rendered = {text, element:window.hakoWorkshopMarkdown.render(text)}; child.markdown.set(entry.id,rendered); }
          row.append(rendered.element);
        } else row.append(node('div',text,'workshop-message-text'));
        if (entry.kind === 'followup') row.append(node('small',stateName(entry.state)));
      }
      const turn = footers.get(entry.id), metadata = turn ? completionMetadata(turn) : null;
      if (metadata) row.append(metadata);
      if (entry.role === 'assistant' && entry.kind !== 'imageGeneration' && entry.text?.trim()) row.append(button('引用到主会话', () => quoteSidechat(child, entry.text), 'quiet workshop-sidechat-quote'));
      rows.push(row);
    }
    if (!rows.length) rows.push(node('p', child ? child.thread && !child.historyLoaded ? '正在读取侧聊…' : '基于主会话当前上下文提问，主任务继续执行。' : state?.loading ? '正在读取侧聊…' : '选择主会话后开始侧聊。', 'empty'));
    const oldTop = target.scrollTop; target.replaceChildren(...rows); target.scrollTop = atBottom ? target.scrollHeight : oldTop;
  }
  function bindSideThread(child, thread) {
    if (!thread) return;
    if (thread === child.owner.view.thread || child.thread && child.thread !== thread) throw new Error('侧聊会话标识不一致，请刷新列表核对。');
    if (!child.thread) { child.owner.children.delete('new'); child.thread = thread; child.owner.children.set(thread, child); }
  }
  async function loadSideHistory(child, more = false) {
    if (!child.thread || child.loading || more && !child.historyCursor) return;
    const state = child.owner, generation = epoch, oldHeight = $('workshop-sidechat-transcript').scrollHeight, oldTop = $('workshop-sidechat-transcript').scrollTop;
    child.loading = true;
    try {
      const result = await call(state.view.computer, 'history.read', {threadId:child.thread, ...(more ? {cursor:child.historyCursor} : {})});
      if (generation !== epoch) return;
      if (result.threadId && result.threadId !== child.thread || result.parentThreadId && result.parentThreadId !== state.view.thread) throw new Error('侧聊历史不属于当前会话。');
      if (more && result.nextCursor && result.nextCursor === child.historyCursor) throw new Error('侧聊消息游标未前进，请重试。');
      const loaded = child.historyLoaded; child.history = mergeHistory(mergedEntries(child), result.entries, more);
      for (const entry of result.entries) if (entry.role === 'user' && entry.kind !== 'followup') child.live.delete(entry.id);
      if (more || !loaded) child.historyCursor = result.nextCursor;
      child.historyLoaded = true;
      if (result.operationId && result.operationId !== child.operation && !child.pending) { child.operation = result.operationId; child.cursor = 0; }
      if (sideCurrent(child)) { drawSidechat(); if (more) $('workshop-sidechat-transcript').scrollTop = oldTop + $('workshop-sidechat-transcript').scrollHeight - oldHeight; }
    } catch (e) { if (generation === epoch) child.error = e.message; }
    finally { child.loading = false; if (sideCurrent(child)) drawSidechat(); }
  }
  function applySidePage(child, page) {
    if (!Number.isSafeInteger(page.cursor) || page.cursor < child.cursor) return;
    if (page.hasMore && page.cursor === child.cursor) throw new Error('侧聊事件游标未前进，请重试。');
    if (page.cursor > child.cursor) for (const entry of page.events) {
      const previous = child.live.get(entry.id);
      child.live.set(entry.id, preserveItemTiming(entry.kind === 'delta' ? {...entry,kind:'item',text:(previous?.text || '') + entry.text} : entry, previous));
    }
    child.cursor = page.cursor; bindSideThread(child,page.operation.threadId);
    child.state = page.operation.state; child.operationInfo = page.operation; child.approvals = page.approvals || [];
    if (page.operation.message) child.error = page.operation.message;
    try { saveSide(child.owner); } catch { child.error = '无法保存侧聊状态，请检查浏览器存储。'; }
    if (sideCurrent(child)) drawSidechat();
  }
  async function readSideOperation(child, version) {
    let page;
    do {
      page = await call(child.owner.view.computer,'operation.read',{operationId:child.operation,cursor:child.cursor});
      if (!sideCurrent(child) || version !== sideVersion) return;
      applySidePage(child,page);
    } while (page.hasMore);
  }
  async function resumeSide(child) {
    if (!sideCurrent(child) || !online() || child.syncing || child.sending) return;
    child.syncing = true; child.resumed = true;
    const version = sideVersion; drawSidechat();
    try {
      if (child.thread) await loadSideHistory(child);
      if (!sideCurrent(child) || version !== sideVersion) return;
      if (child.operation) await readSideOperation(child,version);
      if (sideCurrent(child) && version === sideVersion && child.operation && running(child.state)) watchSide(child);
    } catch (e) { if (sideCurrent(child) && version === sideVersion) reconnectSide(child,e.message); }
    finally { child.syncing = false; if (sideCurrent(child)) { drawSidechat(); if (!child.resumed) syncSidechatVisibility(); } }
  }
  function reconnectSide(child, message) {
    stopSideStream(); child.error = message;
    if (!sideCurrent(child)) return;
    drawSidechat(); const version = sideVersion;
    sideReconnect = setTimeout(() => { sideReconnect = null; if (sideCurrent(child) && version === sideVersion) { child.resumed = false; void resumeSide(child); } },3000);
  }
  function watchSide(child) {
    if (!sideCurrent(child) || sideSource || !child.operation || !running(child.state)) return;
    const source = window.hakoWorkshopConnection.watch(child.owner.view.computer,child.operation,child.cursor); sideSource = source;
    source.onmessage = event => {
      if (!sideCurrent(child) || source !== sideSource) return;
      try {
        const frame = JSON.parse(event.data);
        if (frame.kind === 'failure') throw new Error(frame.error?.message || '侧聊连接已断开。');
        child.error = ''; applySidePage(child,frame.result);
        if (!running(child.state) && !frame.result.hasMore) { stopSideStream(); void loadSideHistory(child); void loadSideList(child.owner); }
      } catch (e) { reconnectSide(child,e.message); }
    };
    source.onerror = () => { if (source === sideSource) reconnectSide(child,'侧聊连接中断，正在重新读取回复…'); };
  }
  async function sendSide(retry = false) {
    const state = sideParent, child = state?.child;
    if (!child || !sideCurrent(child) || !online() || child.sending || child.syncing || state.invalid || child.pending && !retry) return;
    child.error = '';
    try {
      if (!child.pending) {
        child.draft = $('workshop-sidechat-message').value;
        if (!child.draft.trim()) return;
        const queue = running(child.state) && !!child.operation, parent = state.view;
        child.pending = {method:queue ? 'message.queue' : 'turn.start', requestId:crypto.randomUUID(), draft:child.draft, autoSteer:queue && globalDefaults().delivery === 'steer', steerRequestId:crypto.randomUUID(),
          params:queue ? {operationId:child.operation} : {applicationId:parent.app.id, ...(child.thread ? {threadId:child.thread} : {parentThreadId:parent.thread,name:'侧聊 · ' + child.draft.slice(0,60)}),
            model:parent.model, permission:'ask', serviceTier:parent.tier, ...(parent.effort ? {reasoningEffort:parent.effort} : {})}};
      }
      saveSide(state);
    } catch { child.error = '无法保存待发送侧聊，请检查浏览器存储后重试。'; drawSidechat(); return; }
    const pending = child.pending, generation = epoch; child.sending = true; drawSidechat();
    try {
      const result = pending.queueResult || await call(state.view.computer,pending.method,{...pending.params,requestId:pending.requestId,message:pending.draft},false);
      if (generation !== epoch) return;
      if (!result?.id) throw new Error('侧聊发送结果不完整，请核对后重试。');
      if (pending.autoSteer) {
        if (!Number.isInteger(result.revision)) throw new Error('排队结果不完整，请核对后重试。');
        pending.queueResult = result; saveSide(state);
        try {
          const steered = await call(state.view.computer,'message.steer',{operationId:pending.params.operationId,messageId:result.id,revision:result.revision,requestId:pending.steerRequestId},false);
          if (!['steered','starting'].includes(steered.state)) throw new Error('侧聊追加结果待确认，请核对后重试。');
        } catch (e) { if (!['codex_turn_finished','codex_message_changed','codex_busy','codex_mode_conflict'].includes(e.cause)) throw e; child.error = '消息已排队，未能自动追加：' + e.message; }
      }
      if (generation !== epoch) return;
      if (pending.method === 'turn.start') { child.operation = result.id; child.operationInfo = result; child.cursor = 0; child.state = result.state; bindSideThread(child,result.threadId); }
      child.title = child.title === '新侧聊' ? pending.draft.slice(0,60) : child.title;
      child.live.set(pending.requestId,{id:pending.requestId,kind:pending.method === 'message.queue' ? 'followup' : 'item',role:'user',text:pending.draft,state:result.state,turnId:result.turnId});
      child.pending = null; if (child.draft === pending.draft) child.draft = '';
      saveSide(state);
      if (sideCurrent(child)) { $('workshop-sidechat-message').value = child.draft; stopSideStream(); child.resumed = false; }
    } catch (e) {
      if (generation !== epoch) return;
      if (!pending.queueResult && ['invalid_params','codex_workspace_invalid','codex_busy','codex_sidechat_deleted','codex_queue_full'].includes(e.cause)) child.pending = null;
      child.error = e.message;
      try { saveSide(state); } catch { child.error += '；本地状态保存失败。'; }
    } finally { child.sending = false; if (sideCurrent(child)) { drawSidechat(); syncSidechatVisibility(); } }
  }
  function quoteSidechat(child, text) {
    if (!sideCurrent(child)) return;
    const parent = child.owner.view;
    if (parent.pending || parent.sending) { child.error = '主会话正在确认发送结果，请稍后引用。'; drawSidechat(); return; }
    saveDraft(); const value = (parent.draft ? parent.draft + '\n\n' : '') + '来自侧聊的建议：\n\n' + text;
    if (value.length > 4000) { child.error = '引用后超过 4000 字符，请先精简主会话草稿或侧聊内容。'; drawSidechat(); return; }
    parent.draft = value; $('workshop-message').value = value;
    if (planNarrow.matches) { planDrawerOpen = false; drawPlanLayout(); }
    $('workshop-message').focus(); drawProjects();
  }
  function drawSideApprovals(child) {
    const target = $('workshop-sidechat-approvals'), signature = JSON.stringify([child?.owner.id,child?.operation,child?.approvals]);
    if (target.sideSignature === signature) return;
    target.sideSignature = signature;
    target.replaceChildren(...(child?.approvals || []).map(approval => {
      const form = node('form',undefined,'workshop-approval'), answers = new Map();
      form.append(node('strong',approval.kind === 'question' ? '侧聊需要补充信息' : '侧聊等待确认'),node('p',approval.detail));
      for (const question of approval.questions || []) {
        const label = node('label',question.question), input = node('input'); input.required = true; input.maxLength = 2000;
        label.append(input); form.append(label); answers.set(question.id,input);
        for (const value of question.options) form.append(button(value,() => { input.value = value; }));
      }
      let busy = false;
      const send = async decision => {
        if (busy || !sideCurrent(child)) return;
        busy = true;
        try {
          await call(child.owner.view.computer,'approval.reply',{operationId:child.operation,approvalId:approval.id,
            ...(approval.kind === 'question' ? {answers:Object.fromEntries([...answers].map(([id,input]) => [id,input.value]))} : {decision})},false);
          child.resumed = false;
          if (sideCurrent(child)) syncSidechatVisibility();
        } catch (e) { child.error = e.message; if (sideCurrent(child)) drawSidechat(); }
        finally { busy = false; }
      };
      if (approval.kind === 'question') {
        const submit = node('button','提交回答','primary'); submit.type = 'submit'; form.append(submit);
        form.addEventListener('submit',async event => { event.preventDefault(); submit.disabled = true; try { await send(); } finally { submit.disabled = false; } });
      } else form.append(button('允许本次',() => send('accept')),button('拒绝',() => send('decline')));
      return form;
    }));
  }
  $('workshop-sidechat-new').addEventListener('click', () => { if (sideParent && !$('workshop-sidechat-new').disabled) { chooseSideChild(sideParent,sideChild(sideParent)); $('workshop-sidechat-message').focus(); } });
  $('workshop-sidechat-session').addEventListener('change', () => {
    const child = sideParent?.children.get($('workshop-sidechat-session').value);
    if (child) chooseSideChild(sideParent,child);
  });
  async function refreshSidechat() {
    const state = sideParent;
    if (!state || !sideVisible()) return;
    await loadSideList(state);
    if (state === sideParent && state.child) { state.child.resumed = false; syncSidechatVisibility(); }
  }
  $('workshop-sidechat-refresh').addEventListener('click', refreshSidechat);
  $('workshop-sidechat-list-more').addEventListener('click', () => { if (sideParent) void loadSideList(sideParent,true); });
  $('workshop-sidechat-compose').addEventListener('submit', event => { event.preventDefault(); void sendSide(); });
  $('workshop-sidechat-retry').addEventListener('click', () => sendSide(true));
  $('workshop-sidechat-message').addEventListener('input', () => {
    const child = sideParent?.child; if (!child || child.pending) return;
    child.draft = $('workshop-sidechat-message').value;
    try { saveSide(sideParent); } catch { child.error = '侧聊草稿保存失败，请检查浏览器存储。'; drawSidechat(); }
  });
  $('workshop-sidechat-message').addEventListener('keydown', event => {
    if (event.key !== 'Enter' || event.isComposing || event.keyCode === 229) return;
    if (event.ctrlKey || event.metaKey) { event.preventDefault(); const input = $('workshop-sidechat-message'); input.setRangeText('\n',input.selectionStart,input.selectionEnd,'end'); input.dispatchEvent(new Event('input',{bubbles:true})); }
    else if (!event.shiftKey && !event.altKey) { event.preventDefault(); if (!$('workshop-sidechat-send').disabled) void sendSide(); }
  });
  $('workshop-sidechat-stop').addEventListener('click', async () => {
    const child = sideParent?.child; if (!child?.operation || child.stopping) return;
    child.stopping = true; drawSidechat();
    try { await call(child.owner.view.computer,'turn.stop',{operationId:child.operation},false); child.resumed = false; }
    catch (e) { child.error = e.message; }
    finally { child.stopping = false; if (sideCurrent(child)) { drawSidechat(); syncSidechatVisibility(); } }
  });
  document.addEventListener('visibilitychange',syncSidechatVisibility);
  window.addEventListener('pagehide',stopSideStream);
  setInterval(() => { if (sideVisible()) void refreshSidechat(); },20000);

  window.hakoWorkshop = {
    async start() { if (enabled) return; enabled = true; epoch++; await refreshAll(); },
    setVisible(visible) {
      if (!visible) { prototypeRequest++; cancelPrototypeChoice(); }
      else drawPrototype(selected);
    },
    reset() {
      enabled = false; epoch++; catalogVersion++; approvalSignature = ''; stopStream();
      window.hakoWorkshopConnection.close();
      window.hakoWorkshopCommands?.reset();
      resetSidechats(); sidechatOpen = false; prototypeOpen = false; prototypeRequest++; cancelPrototypeChoice();
      imageObserver.disconnect(); imageQueue.length = 0;
      for (const view of conversations.values()) {
        for (const record of view.prototypeRecords?.values() || []) revokePrototype(record);
        for (const file of view.attachments) URL.revokeObjectURL(file.url);
        for (const image of view.images.values()) if (image.url) URL.revokeObjectURL(image.url);
      }
      conversations.clear(); localCatalog.clear(); collapsed.clear(); selected = null; computer = ''; computers = []; applications = []; sessions = []; models = []; catalogCursor = null;
      drawPrototype(null);
      if (previewURL) URL.revokeObjectURL(previewURL); previewURL = null;
      $('workshop-preview-dialog').close(); $('workshop-preview-frame').removeAttribute('src');
      $('workshop-connection-editor').close(); $('workshop-connection-dialog').close(); $('workshop-settings-dialog').close(); $('workshop-worktree-dialog').close();
      worktreeView = null; worktreeStates.clear(); $('workshop-more-menu').open = false; $('workshop-connection-token').value = '';
      $('workshop-transcript').replaceChildren($('workshop-history-more'));
      for (const id of ['workshop-projects', 'workshop-approvals', 'workshop-attachments']) $(id).replaceChildren();
      $('workshop-message').value = ''; error('');
      drawConversation();
    }
  };
  function drawDefaultModelDetails(effort = '', tier = '') {
    const model = models.find(item => item.id === $('workshop-default-model').value);
    const effortItems = [{id:'',name:'默认'}, ...(model?.reasoningEfforts || []).map(item => ({id:item.id,name:item.id}))];
    const tierItems = [{id:'',name:'默认'}, ...(model?.serviceTiers || [])];
    if (effort && !effortItems.some(item => item.id === effort)) effortItems.push({id:effort,name:effort});
    if (tier && !tierItems.some(item => item.id === tier)) tierItems.push({id:tier,name:tier});
    options('workshop-default-effort', effortItems, effort, ''); options('workshop-default-tier', tierItems, tier, '');
  }
  function loadDefaultsForm() {
    const saved = globalDefaults(), available = [{id:'',name:'Codex 默认'}, ...models];
    if (saved.model && !available.some(item => item.id === saved.model)) available.push({id:saved.model,name:saved.model});
    options('workshop-default-model', available, saved.model, ''); drawDefaultModelDetails(saved.effort, saved.tier);
    $('workshop-default-delivery').value = saved.delivery; $('workshop-defaults-status').textContent = '';
  }
  function showConfigTab(tab) {
    $('workshop-config-connection-panel').hidden = tab !== 'connections'; $('workshop-config-defaults-panel').hidden = tab !== 'defaults';
    $('workshop-config-connections').setAttribute('aria-selected', String(tab === 'connections'));
    $('workshop-config-defaults').setAttribute('aria-selected', String(tab === 'defaults'));
  }
  $('workshop-config-connections').addEventListener('click', () => showConfigTab('connections'));
  $('workshop-config-defaults').addEventListener('click', () => showConfigTab('defaults'));
  $('workshop-default-model').addEventListener('change', () => drawDefaultModelDetails());
  $('workshop-defaults-form').addEventListener('submit', event => {
    event.preventDefault();
    try {
      localStorage.setItem(defaultsKey, JSON.stringify({model:$('workshop-default-model').value, effort:$('workshop-default-effort').value,
        tier:$('workshop-default-tier').value, delivery:$('workshop-default-delivery').value}));
      $('workshop-connection-dialog').close(); drawControls(selected);
    } catch { $('workshop-defaults-status').textContent = '无法保存设置，请检查浏览器存储空间或权限。'; }
  });
  const connectionDraft = () => ({...connectionInitial, name:$('workshop-connection-name').value,
    address:$('workshop-connection-address').value, appId:$('workshop-connection-app').value, token:$('workshop-connection-token').value});
  let connectionInitial = {}, connectionBusy = false;
  function connectionStatus(message) { $('workshop-connection-status').textContent = message; }
  function connectionLocked(value) {
    connectionBusy = value;
    for (const id of ['name','address','app','token','test','save','forget','reveal','editor-close']) $('workshop-connection-' + id).disabled = value;
  }
  function editConnection(value) {
    connectionInitial = value || {};
    for (const [id, field] of [['name','name'],['address','address'],['app','appId'],['token','token']]) $('workshop-connection-' + id).value = connectionInitial[field] || '';
    $('workshop-connection-token').type = 'password'; $('workshop-connection-reveal').textContent = '显示';
    $('workshop-connection-forget').hidden = !connectionInitial.id;
    $('workshop-connection-editor-heading').textContent = value ? '编辑连接' : '添加连接';
    connectionStatus('');
    $('workshop-connection-editor').showModal();
  }
  function drawConnectionList() {
    const values = window.hakoWorkshopConnection.list(), activeId = window.hakoWorkshopConnection.load()?.id;
    $('workshop-connection-list-status').textContent = '';
    $('workshop-connection-list').replaceChildren(...values.map(item => {
      const selected = item.id === activeId, status = computers.find(pc => pc.id === item.id);
      const row = node('div', '', 'workshop-connection-card');
      row.setAttribute('data-selected', String(selected));
      const choose = action('', () => {
        if (item.id !== computer) { switchComputer(item.id); drawConnectionList(); }
      }, 'workshop-connection-select');
      choose.setAttribute('aria-pressed', String(selected));
      choose.setAttribute('aria-label', '使用连接：' + item.name);
      const icon = node('span', '', 'workshop-connection-device'); icon.setAttribute('aria-hidden', 'true');
      const info = node('span', '', 'workshop-connection-info'), title = node('span', '', 'workshop-connection-title');
      title.append(node('strong', item.name));
      if (selected) title.append(node('span', '当前使用', 'workshop-connection-current'));
      info.append(title, node('span', item.address, 'workshop-connection-address'));
      const state = selected ? (status?.online ? '在线' : status?.checked ? '离线' : '待连接') : '未连接';
      info.append(node('span', state, 'workshop-connection-state' + (selected && status?.online ? ' online' : '')));
      choose.append(icon, info);
      const edit = action('编辑', () => editConnection(item), 'quiet workshop-connection-edit');
      edit.setAttribute('aria-label', '编辑连接：' + item.name);
      row.append(choose, edit); return row;
    }));
    if (!values.length) {
      const empty = node('div', '', 'workshop-connections-empty');
      empty.append(node('strong', '还没有连接电脑'), node('p', '添加连接后，即可查看这台电脑的项目和会话。'));
      $('workshop-connection-list').append(empty);
    }
  }
  function switchComputer(id) {
    saveDraft(); stopStream(); catalogVersion++;
    if (id) window.hakoWorkshopConnection.select(id);
    else window.hakoWorkshopConnection.close();
    computer = id || ''; selected = null; applications = []; sessions = []; models = []; catalogCursor = null;
    computers = computers.map(item => ({...item, online:false, checked:false}));
    drawProjects(); drawConversation(); void refreshAll(false);
  }
  $('workshop-connection-open').addEventListener('click', () => {
    try { drawConnectionList(); }
    catch { $('workshop-connection-list').replaceChildren(); $('workshop-connection-list-status').textContent = '无法读取本地连接，请检查浏览器存储。'; }
    loadDefaultsForm(); showConfigTab('connections'); $('workshop-connection-dialog').showModal();
  });
  $('workshop-connection-add').addEventListener('click', () => editConnection(null));
  async function backupConnections(operation) {
    const session = epoch, panel = $('workshop-connection-dialog');
    const buttons = [$('workshop-backup-save'), $('workshop-backup-pull')];
    buttons.forEach(button => { button.disabled = true; });
    try {
      await window.hakoConnectionBackup.run({operation, kind:'workshop', scope:'all',
        current:() => enabled && epoch === session && panel.open,
        snapshot:() => window.hakoWorkshopConnection.exportBackup(),
        restore:value => { const count = window.hakoWorkshopConnection.importBackup(value); drawConnectionList(); return count; },
        status:message => { $('workshop-backup-status').textContent = message; }});
    } finally { buttons.forEach(button => { button.disabled = false; }); }
  }
  $('workshop-backup-save').addEventListener('click', () => backupConnections('save'));
  $('workshop-backup-pull').addEventListener('click', () => backupConnections('pull'));
  $('workshop-connection-dialog').addEventListener('close', () => { window.hakoConnectionBackup?.cancel(); });
  $('workshop-connection-close').addEventListener('click', () => { if (!connectionBusy) $('workshop-connection-dialog').close(); });
  $('workshop-connection-dialog').addEventListener('cancel', event => { if (connectionBusy) event.preventDefault(); });
  function clearConnectionEditor() {
    $('workshop-connection-token').value = ''; $('workshop-connection-token').type = 'password'; connectionInitial = {};
  }
  function closeConnectionEditor() { clearConnectionEditor(); $('workshop-connection-editor').close(); }
  $('workshop-connection-editor-close').addEventListener('click', () => { if (!connectionBusy) closeConnectionEditor(); });
  $('workshop-connection-editor').addEventListener('cancel', event => {
    if (connectionBusy) event.preventDefault(); else clearConnectionEditor();
  });
  $('workshop-connection-editor').addEventListener('close', () => {
    if (!$('workshop-connection-editor').open) clearConnectionEditor();
  });
  $('workshop-connection-reveal').addEventListener('click', () => {
    const field = $('workshop-connection-token'); field.type = field.type === 'password' ? 'text' : 'password';
    $('workshop-connection-reveal').textContent = field.type === 'password' ? '显示' : '隐藏';
  });
  $('workshop-connection-test').addEventListener('click', async () => {
    if (connectionBusy || !$('workshop-connection-form').reportValidity()) return;
    connectionLocked(true); connectionStatus('正在测试工坊连接…');
    try { await window.hakoWorkshopConnection.test(connectionDraft()); connectionStatus('连接成功，可以读取这台电脑的项目和会话。'); }
    catch (e) { connectionStatus(e.message); }
    finally { connectionLocked(false); }
  });
  $('workshop-connection-form').addEventListener('submit', async event => {
    event.preventDefault(); if (connectionBusy) return;
    try {
      const saved = window.hakoWorkshopConnection.save(connectionDraft());
      closeConnectionEditor();
      switchComputer(saved.id); drawConnectionList();
    } catch (e) { connectionStatus(e.message); }
  });
  $('workshop-connection-forget').addEventListener('click', async () => {
    try {
      const removed = connectionInitial.id;
      if (!removed || !await window.hakoDialogs.confirm('删除此连接？保存的连接凭据也会移除。', {title:'删除工坊连接',confirmLabel:'删除',danger:true})) return;
      if (connectionInitial.id !== removed) return;
      window.hakoWorkshopConnection.forget(removed);
      closeConnectionEditor();
      if (removed === computer) switchComputer(window.hakoWorkshopConnection.load()?.id || '');
      else void refreshAll(false);
      drawConnectionList();
    } catch (e) { connectionStatus(e.message); }
  });
  for (const row of document.querySelectorAll('.workshop-connection-field')) row.addEventListener('click', event => {
    if (event.target.closest('button,input,textarea,select,a')) return;
    const input = row.querySelector('input'); if (!input.disabled && !input.readOnly) input.focus();
  });
  window.addEventListener('storage', event => {
    if (enabled && (['hako.workshop.connection.v1','hako.workshop.connections.additional.v1','hako.workshop.selected.v1'].includes(event.key) || event.key === null)) {
      window.hakoWorkshop.reset(); void window.hakoWorkshop.start();
    }
  });
  $('workshop-refresh').addEventListener('click', () => refreshAll(false));
  function setSessionFilter(filter) {
    sessionFilter = filter;
    $('workshop-tab-active').setAttribute('aria-selected', String(filter === 'active'));
    $('workshop-tab-all').setAttribute('aria-selected', String(filter === 'all'));
    $('workshop-archive-label').hidden = filter !== 'all';
    if (filter === 'active' && $('workshop-archived').checked) {
      $('workshop-archived').checked = false; catalogVersion++; sessions = []; catalogCursor = null;
      drawProjects(); void refreshCatalog(false, false); return;
    }
    drawProjects();
    if (filter === 'active' && catalogCursor) void refreshCatalog(true, false);
  }
  $('workshop-tab-active').addEventListener('click', () => setSessionFilter('active'));
  $('workshop-tab-all').addEventListener('click', () => setSessionFilter('all'));
  $('workshop-archived').addEventListener('change', () => { saveDraft(); stopStream(); catalogVersion++; selected = null; sessions = []; catalogCursor = null; drawConversation(); drawProjects(); void refreshCatalog(false, false); });
  $('workshop-transcript').addEventListener('scroll', () => {
    if (selected && markRead(selected, selected.latestCompletionId)) drawProjects();
  });
  $('workshop-sidebar').addEventListener('scroll', () => {
    const sidebar = $('workshop-sidebar');
    if (catalogCursor && !catalogBusy && sidebar.scrollTop + sidebar.clientHeight >= sidebar.scrollHeight - 48) void refreshCatalog(true, false);
  });
  $('workshop-history-more').addEventListener('click', () => { if (selected) void loadHistory(selected, true); });
  $('workshop-model').addEventListener('change', () => { if (selected) { selected.model = $('workshop-model').value; selected.effort = ''; selected.tier = ''; persistSettings(selected); } drawModelDetails(); });
  for (const [id, field, event] of [['effort','effort','change'], ['tier','tier','change'], ['permission','permission','change'], ['session-name','name','input'], ['system-prompt','prompt','input']]) {
    $('workshop-' + id).addEventListener(event, () => { if (selected) { selected[field] = $('workshop-' + id).value; persistSettings(selected); } });
  }
  $('workshop-message').addEventListener('input', saveDraft);
  $('workshop-message').addEventListener('keydown', event => {
    if (event.key !== 'Enter' || event.isComposing || event.keyCode === 229) return;
    if (event.ctrlKey || event.metaKey) {
      event.preventDefault(); const input = $('workshop-message');
      input.setRangeText('\n', input.selectionStart, input.selectionEnd, 'end');
      input.dispatchEvent(new Event('input', {bubbles:true})); return;
    }
    if (!event.shiftKey && !event.altKey) { event.preventDefault(); if (!$('workshop-send').disabled) void sendMessage(); }
  });
  $('workshop-compose').addEventListener('submit', event => { event.preventDefault(); void sendMessage(); });
  $('workshop-retry').addEventListener('click', () => sendMessage(true));
  $('workshop-stop').addEventListener('click', async () => {
    const view = selected; if (!view?.operation) return;
    $('workshop-stop').disabled = true;
    try { await call(view.computer, 'turn.stop', {operationId:view.operation}, false); await readOperation(view); }
    catch (e) { if (current(view)) error(e.message); }
    finally { if (current(view)) drawControls(view); }
  });
  $('workshop-more-toggle').addEventListener('click', event => { if (!selected) event.preventDefault(); });
  $('workshop-settings-open').addEventListener('click', () => {
    if (!selected) return;
    $('workshop-more-menu').open = false; $('workshop-settings-dialog').showModal();
  });
  $('workshop-settings-close').addEventListener('click', () => $('workshop-settings-dialog').close());
  $('workshop-archive').addEventListener('click', async () => {
    const view = selected; if (!view?.thread) return;
    $('workshop-more-menu').open = false;
    $('workshop-archive').disabled = true;
    try {
      await call(view.computer, 'thread.archive', {threadId:view.thread, archived:!view.archived}, false);
      localCatalog.delete(view);
      view.archived = !view.archived;
      if (current(view)) { stopStream(); selected = null; drawConversation(); await refreshCatalog(false, false); }
    } catch (e) { if (current(view)) { error(e.message); drawControls(view); } }
  });
  async function addImages(view, files) {
    if (!view || !online() || view.sending || view.preparing || view.pending || view.archived || !files.length) return;
    const generation = epoch;
    view.preparing = true; drawControls(view);
    try {
      if (files.length + view.attachments.length > 3) throw new Error('每条消息最多添加三张图片。');
      for (const file of files) {
        const image = await prepareImage(file);
        if (!enabled || epoch !== generation || view.pending) { URL.revokeObjectURL(image.url); break; }
        view.attachments.push(image);
      }
    } catch (e) { if (current(view)) error(e.message); }
    finally {
      view.preparing = false;
      if (current(view)) { drawAttachments(view); drawControls(view); drawProjects(); }
    }
  }
  $('workshop-attach').addEventListener('click', () => $('workshop-files').click());
  $('workshop-files').addEventListener('change', event => {
    const files = [...event.target.files]; event.target.value = '';
    void addImages(selected, files);
  });
  $('workshop-message').addEventListener('paste', event => {
    const items = [...(event.clipboardData?.items || [])];
    const files = items.filter(item => item.kind === 'file' && item.type.startsWith('image/'))
      .map(item => item.getAsFile()).filter(Boolean);
    if (!files.length) return;
    if (!event.clipboardData.getData('text/plain')) event.preventDefault();
    void addImages(selected, files);
  });
  $('workshop-preview-close').addEventListener('click', () => $('workshop-preview-dialog').close());
  $('workshop-preview-dialog').addEventListener('close', () => { $('workshop-preview-frame').removeAttribute('src'); if (previewURL) URL.revokeObjectURL(previewURL); previewURL = null; });
  document.addEventListener('visibilitychange', () => { if (!enabled) return; if (document.hidden) stopStream(); else void refreshAll(); });
  window.addEventListener('pagehide', stopStream);
  setInterval(() => { if (enabled && csrf && !document.hidden) void refreshAll(); }, 20000);
})();
