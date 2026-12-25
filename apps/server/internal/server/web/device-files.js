'use strict';

const deviceFileProtocol = (() => {
  const limit = 256 * 1024, block = 8192;
  const formats = {
    utf8: ['utf-8', []], 'utf8-bom': ['utf-8', [239,187,191]],
    'utf16-le': ['utf-16le', [255,254]], 'utf16-be': ['utf-16be', [254,255]]
  };
  function check(ok, message = '设备返回的文件数据无效，请重新读取。') {
    if (!ok) throw new Error(message);
  }
  function validName(name) {
    return typeof name === 'string' && name.length > 0 && name.length <= 255 &&
      !/[<>:"/\\|?*\x00-\x1f]|[. ]$/.test(name) &&
      !/^(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[1-9¹²³])$/i.test(name.split('.')[0].trimEnd());
  }
  const validPath = path => typeof path === 'string' && path.length <= 2048 && (!path || path.split('/').every(validName));
  const child = (path, name) => path ? path + '/' + name : name;
  const hash = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
  const size = value => Number.isSafeInteger(value) && value >= 0;
  function page(result, path, offset) {
    const {root, entries, nextOffset, truncated} = result;
    check(result.path === path && validPath(path) && typeof root === 'string' && root &&
      typeof truncated === 'boolean' && Array.isArray(entries) && entries.length <= 100 &&
      entries.every(e => e && validName(e.name) && validPath(e.path) && e.path === child(path, e.name) &&
        hash(e.revision) && size(e.size) && Number.isSafeInteger(e.modifiedAt) &&
        [e.directory, e.link, e.readOnly, e.hidden].every(flag => typeof flag === 'boolean')) &&
      new Set(entries.map(e => e.path)).size === entries.length &&
      (nextOffset == null || (entries.length && nextOffset === offset + entries.length && nextOffset <= 10000)));
    return result;
  }
  async function digest(bytes) {
    const data = await crypto.subtle.digest('SHA-256', bytes);
    return Array.from(new Uint8Array(data), b => b.toString(16).padStart(2, '0')).join('');
  }
  function encode(text, encoding) {
    check(Object.hasOwn(formats, encoding) && text.isWellFormed(), '文本编码无效。');
    const [charset, bom] = formats[encoding];
    const utf8 = charset === 'utf-8' ? new TextEncoder().encode(text) : null;
    const length = bom.length + (utf8 ? utf8.length : text.length * 2);
    check(length <= limit, '保存内容不能超过 256 KB。');
    const bytes = new Uint8Array(length);
    bytes.set(bom);
    if (utf8) bytes.set(utf8, bom.length);
    else {
      const view = new DataView(bytes.buffer);
      for (let i = 0; i < text.length; i++) view.setUint16(2 + i * 2, text.charCodeAt(i), charset === 'utf-16le');
    }
    return bytes;
  }
  async function read(call, path) {
    let offset = 0, revision, encoding, bytes;
    for (;;) {
      const part = await call('query.files.read', {path, offset, ...(revision && {revision})});
      check(size(part.size) && typeof part.editable === 'boolean');
      if (part.encoding == null) {
        check(!offset && !part.editable && part.nextOffset == null);
        return {editable:false, reason:part.reason || '不支持预览此文件。'};
      }
      check(part.size <= limit && hash(part.revision) && Object.hasOwn(formats, part.encoding) &&
        typeof part.data === 'string' && part.data.length <= 10924);
      if (!bytes) {
        bytes = new Uint8Array(part.size);
        revision = part.revision; encoding = part.encoding;
      }
      const chunk = Uint8Array.from(atob(part.data), c => c.charCodeAt(0));
      check(part.size === bytes.length && part.revision === revision && part.encoding === encoding &&
        chunk.length <= block && offset + chunk.length <= bytes.length);
      bytes.set(chunk, offset);
      offset += chunk.length;
      if (part.nextOffset != null) {
        check(chunk.length && part.nextOffset === offset && offset < bytes.length);
        continue;
      }
      const [charset, bom] = formats[encoding];
      check(offset === bytes.length && bom.every((b,i) => bytes[i] === b) && await digest(bytes) === revision,
        '文件内容或编码校验失败，请重新读取。');
      const text = new TextDecoder(charset, {fatal:true, ignoreBOM:true}).decode(bytes.subarray(bom.length));
      // A textarea normalizes line endings to LF. Restore the file's line endings on save.
      const endings = [...text.matchAll(/\r\n?|\n/g)].map(m => m[0]);
      return {revision, encoding, editable:part.editable, reason:part.reason, text:text.replace(/\r\n?/g, '\n'), endings};
    }
  }
  async function upload(call, requestId, path, doc, text) {
    const {revision, encoding, endings} = doc;
    let line = 0;
    const bytes = encode(text.replace(/\n/g, () => endings[line++] || endings[0] || '\n'), encoding);
    const sha256 = await digest(bytes);
    const begin = await call('action.files.write.begin', {requestId, path, revision, encoding, sha256, size:bytes.length});
    check(begin.offset === 0, '传输起点无效。');
    for (let offset = 0; offset < bytes.length; offset += block) {
      const bytesPart = bytes.subarray(offset, offset + block);
      const data = btoa(String.fromCharCode(...bytesPart));
      const reply = await call('action.files.write.chunk', {requestId, offset, data});
      check(reply.offset === offset + bytesPart.length, '传输位置无效。');
    }
    return sha256;
  }
  function receipt(reply, id, path, revision) {
    check(reply.requestId === id && validPath(reply.path) && ['completed','failed','unknown'].includes(reply.state) &&
      (reply.revision == null || hash(reply.revision)), '操作回执无效，请核对原操作。');
    check(reply.state !== 'unknown', reply.error || '操作结果不确定，请刷新目录核对。');
    check((path == null || reply.path === path) && (reply.state !== 'completed' || !revision || reply.revision === revision),
      '回执与原操作不一致，请核对结果。');
  }
  return {check, validName, validPath, child, page, read, upload, receipt};
})();

window.hakoFiles = (() => {
  const protocol = deviceFileProtocol;
  const el = id => $('files-' + id);
  const supports = agent => agent.capabilities?.some(c => c.name === 'query.files.list' && c.version === 1);
  const {check} = protocol;
  let devices = [], current = null, requested = null;

  function error(message = '') {
    el('error').textContent = message;
    el('error').hidden = !message;
  }
  function dirty() {
    return current?.doc?.editable && current.doc.text !== el('text').value;
  }
  function controls() {
    const s = current;
    const busy = !!s?.busy, offline = !s?.online, locked = busy || offline, disabled = locked || !!s?.pending;
    el('device').disabled = !devices.length || !!s?.writing;
    el('state').textContent = !s ? '暂无支持文件管理的 Kage 设备' :
      !s.online ? '设备已离线' : s.busy || s.notice || '在线';
    el('pending').hidden = !s?.pending;
    el('check').disabled = locked;
    el('ack').disabled = busy;
    el('browser').hidden = !!s?.doc;
    el('create').hidden = !!s?.doc;
    el('editor').hidden = !s?.doc;
    for (const id of ['new-folder','new']) el(id).disabled = disabled || !s?.root;
    for (const id of ['query','find','clear','hidden','refresh','more','reload']) el(id).disabled = locked;
    el('path').inert = el('rows').inert = locked;
    if (el('rows').dataset.locked !== String(disabled)) {
      el('rows').dataset.locked = String(disabled);
      for (const button of el('rows').querySelectorAll('.files-change')) button.disabled = disabled;
    }
    el('back').disabled = busy;
    el('text').readOnly = !s?.doc?.editable || !!s.writing;
    el('save').disabled = disabled || !dirty();
  }
  function ensure(s) {
    check(s === current && s.online && csrf, '设备已离线或登录状态已改变。');
  }
  async function run(status, job, writing = false) {
    const s = current;
    if (!s?.online || s.busy || (writing && s.pending)) return;
    s.busy = status; s.writing = writing; s.notice = '';
    error(); controls();
    const call = async (method, params) => {
      ensure(s);
      const reply = await invokeAgent(s.id, method, 1, params);
      ensure(s);
      if (reply?.error) throw new Error(reply.error.message || messages[reply.error.code] || '设备操作失败。');
      check(reply?.result && typeof reply.result === 'object');
      return reply.result;
    };
    try { await job(s, call); }
    catch (e) { if (s === current) error(e.message); }
    finally {
      s.busy = ''; s.writing = false;
      if (s === current) {
        el('hidden').checked = s.showHidden;
        controls();
      }
    }
  }
  const fullPath = (s, path) => s.root.replace(/\\$/, '') + (path ? '\\' + path.replaceAll('/', '\\') : '');
  function button(text, fn, className) {
    const b = node('button', text, className);
    b.type = 'button'; b.addEventListener('click', fn); return b;
  }
  function formatSize(bytes) {
    if (bytes < 1024) return bytes + ' B';
    const unit = Math.min(4, Math.floor(Math.log2(bytes) / 10));
    return (bytes / 1024 ** unit).toFixed(1) + ' ' + ['B','KB','MB','GB','TB'][unit];
  }
  function row(s, entry) {
    const tr = node('tr'), name = node('td'), actions = node('td');
    const open = button('', () => entry.directory ? load(entry.path, '') : read(entry),
      entry.directory ? 'files-folder' : 'files-file');
    open.append(node('span', entry.name));
    open.disabled = entry.link;
    open.title = entry.link ? '不支持打开链接' : entry.name;
    name.append(open);
    for (const [key, label] of [['link','链接'],['hidden','隐藏'],['readOnly','只读']]) {
      if (entry[key]) name.append(node('small', label));
    }
    actions.append(button('复制路径', async () => {
      try {
        await navigator.clipboard.writeText(fullPath(s, entry.path));
        if (s === current) { s.notice = '路径已复制'; controls(); }
      } catch { if (s === current) error('复制失败，请检查剪贴板权限。'); }
    }));
    if (!entry.link) actions.append(
      button('重命名', () => mutate('rename', entry), 'files-change'),
      button('删除', () => mutate('delete', entry), 'files-change danger'));
    tr.append(name, node('td', entry.directory || entry.link ? '—' : formatSize(entry.size)), node('td', date(entry.modifiedAt)), actions);
    return tr;
  }
  function render(s, more, entries) {
    const path = el('path');
    if (!more) {
      path.replaceChildren(button('用户目录 · ' + s.root, () => load('', '')));
      const parts = s.path ? s.path.split('/') : [];
      parts.forEach((part, i) => path.append('›', button(part, () => load(parts.slice(0, i+1).join('/'), ''))));
      path.lastElementChild.disabled = true;
      path.title = fullPath(s, s.path);
      el('rows').replaceChildren();
      el('scroll').scrollTop = 0;
      el('query').value = s.query;
    }
    el('rows').append(...entries.map(e => row(s, e)));
    delete el('rows').dataset.locked;
    el('clear').hidden = !s.query;
    el('count').textContent = (s.query ? '“' + s.query + '” · ' : '') + '已显示 ' + s.paths.size + ' 项' +
      (s.truncated ? ' · 目录未完整读取，部分项目可能未显示' : '');
    el('empty').hidden = !!s.paths.size;
    el('empty').textContent = s.truncated ? '未读取到可显示的项目' : s.query ? '没有匹配的项目' : '此目录为空';
    el('more').hidden = s.nextOffset == null;
  }
  async function list(s, call, path = s.path, query = s.query, more = false, showHidden = s.showHidden) {
    const offset = more ? s.nextOffset : 0;
    const page = protocol.page(await call('query.files.list', {path, query, offset, showHidden}), path, offset);
    check(!s.root || s.root === page.root, '用户目录已改变，请重新选择设备。');
    if (!more) s.paths = new Set();
    const entries = page.entries.filter(e => !s.paths.has(e.path));
    for (const entry of entries) s.paths.add(entry.path);
    Object.assign(s, {root:page.root, path, query, showHidden, nextOffset:page.nextOffset, truncated:page.truncated || (more && s.truncated)});
    render(s, more, entries);
  }
  function load(...args) {
    return run('正在读取目录…', (s, call) => list(s, call, ...args));
  }
  function clearEditor() {
    el('text').value = ''; el('markdown').replaceChildren();
    el('name').textContent = el('info').textContent = '';
    el('name').title = '';
  }
  function clearDevice() {
    current = null;
    clearEditor(); error();
    el('device').replaceChildren(); el('query').value = ''; el('hidden').checked = false;
    el('rows').replaceChildren(); el('path').replaceChildren(); el('path').title = '';
    el('empty').textContent = el('count').textContent = '';
    el('more').hidden = el('clear').hidden = true;
  }
  function reset() {
    devices = [];
    clearDevice();
    controls();
  }
  function select(agent) {
    clearDevice();
    if (agent) {
      const key = 'sora.files.pending.' + JSON.stringify([$('account').textContent, agent.id, agent.keyId]);
      current = {id:agent.id, keyId:agent.keyId, key, online:agent.online, path:'', query:'', showHidden:false};
      try { current.pending = localStorage.getItem(key); }
      catch { error('无法访问浏览器存储，不能记录写入结果。'); }
    }
    options(); controls();
    if (agent?.online) void load();
  }
  function options() {
    const choices = devices.map(agent => {
      const option = node('option', agent.name + (agent.online ? '' : ' · 离线'));
      option.value = agent.id; return option;
    });
    if (current && !devices.some(a => a.id === current.id && a.keyId === current.keyId)) {
      const missing = node('option', '原设备不可用'); missing.value = ''; choices.unshift(missing);
    }
    el('device').replaceChildren(...choices);
    if (current) el('device').value = choices[0].value === '' ? '' : current.id;
  }
  function updateAgents(agents) {
    devices = agents.filter(supports);
    if (!current) return select(requested || devices.find(a => a.online) || devices[0]);
    const match = devices.find(a => a.id === current.id && a.keyId === current.keyId);
    const reconnect = !current.online && match?.online;
    current.online = !!match?.online;
    options(); controls();
    if (reconnect && !current.doc) void load();
  }
  async function discard() {
    return !dirty() || await window.hakoDialogs.confirm('未保存的文件内容将丢失。', {title:'放弃修改？', danger:true, confirmLabel:'放弃修改'});
  }
  async function switchTo(agent) {
    const s = current;
    if (s?.id === agent.id && s.keyId === agent.keyId) return;
    if (s?.writing) return error('正在写入，请等待操作结束。');
    if (await discard() && current === s) select(agent);
  }
  function open(agent) {
    requested = agent;
    window.hakoNavigation.navigate('/consilium/agents/files');
    requested = null;
    return switchTo(agent);
  }

  function pending(s, id) {
    if (id) localStorage.setItem(s.key, id);
    else if (localStorage.getItem(s.key) === s.pending) localStorage.removeItem(s.key);
    s.pending = id;
    controls();
  }
  async function commit(s, call, method, params, revision) {
    const {requestId} = params;
    ensure(s);
    check(!localStorage.getItem(s.key), '上次操作待核对，请刷新后核对。');
    pending(s, requestId);
    s.expected = {path:params.path ?? s.doc.path, revision, text:revision && el('text').value, doc:s.doc};
    const reply = await call(method, params);
    accept(s, reply);
  }
  function accept(s, reply) {
    protocol.receipt(reply, s.pending, s.expected?.path, s.expected?.revision);
    pending(s, null);
    s.expected = null;
    check(reply.state === 'completed', reply.error || '操作失败，请刷新目录核对。');
    s.notice = '操作已完成';
  }
  async function mutate(operation, entry) {
    const s = current;
    if (!s?.online || s.busy || s.pending || !s.root || entry?.link) return;
    const path = entry?.path ?? s.path, params = {operation, path};
    if (entry) params.revision = entry.revision;
    const title = {createFile:'新建文件', createFolder:'新建文件夹', rename:'重命名', delete:'删除'}[operation];
    if (operation === 'delete') {
      if (!await window.hakoDialogs.confirm('确定永久删除「' + fullPath(s, path) + '」' +
        (entry.directory ? '及其中的全部内容' : '') + '？此操作无法撤销。', {title, danger:true, confirmLabel:'删除'})) return;
    } else {
      const name = await window.hakoDialogs.prompt(fullPath(s, path), {title, value:entry?.name,
        inputLabel:entry?.directory || operation === 'createFolder' ? '文件夹名称' : '文件名称',
        maxLength:255, confirmLabel:entry ? '保存' : '创建'});
      if (name == null || name === entry?.name) return;
      if (!protocol.validName(name) || !protocol.validPath(protocol.child(s.path, name))) {
        return error('名称或路径无效，请检查长度、特殊字符和 Windows 保留名称。');
      }
      params.name = name;
    }
    if (s !== current || el('page').hidden) return;
    await run('正在' + title + '…', async (s, call) => {
      await commit(s, call, 'action.files.mutate', {...params, requestId:crypto.randomUUID()});
      await list(s, call, s.path, entry ? s.query : '');
    }, true);
  }
  function read(entry) {
    return run('正在读取文件…', async (s, call) => {
      const doc = await protocol.read(call, entry.path);
      ensure(s);
      s.doc = {...doc, name:entry.name, path:entry.path};
      clearEditor();
      el('name').textContent = entry.name;
      el('name').title = fullPath(s, entry.path);
      el('text').value = doc.text ?? '';
      el('field').hidden = doc.text == null;
      el('markdown').hidden = true;
      el('preview').hidden = doc.text == null || !/\.(md|markdown)$/i.test(entry.name);
      el('preview').textContent = '预览';
      el('info').textContent = [doc.encoding, doc.reason].filter(Boolean).join(' · ');
    });
  }
  async function save() {
    if (!dirty()) return;
    await run('正在保存…', async (s, call) => {
      const doc = s.doc, text = el('text').value, requestId = crypto.randomUUID();
      const hash = await protocol.upload(call, requestId, doc.path, doc, text);
      await commit(s, call, 'action.files.write.commit', {requestId}, hash);
      Object.assign(doc, {revision:hash, text});
      s.notice = '已保存';
      await list(s, call);
    }, true);
  }
  el('check').onclick = () => run('正在核对结果…', async (s, call) => {
    const reply = await call('query.files.operation', {requestId:s.pending});
    const expected = s.expected;
    accept(s, reply);
    if (expected?.revision && s.doc && s.doc === expected.doc) {
      // A draft can change while its receipt is outstanding. Never mark new edits as saved.
      s.doc.revision = expected.revision;
      s.doc.text = expected.text;
    }
    await list(s, call);
  });
  el('ack').onclick = async () => {
    const s = current;
    if (await window.hakoDialogs.confirm('仅在已检查电脑文件并确认结果后结束等待。', {title:'已手动核对？', confirmLabel:'结束等待'}) &&
      current === s && !s.busy) { pending(s, null); s.expected = null; error(); }
  };
  el('device').onchange = () => {
    const agent = devices.find(a => a.id === el('device').value);
    el('device').value = current?.id || '';
    if (agent) void switchTo(agent);
  };
  el('search').onsubmit = event => { event.preventDefault(); void load(undefined, el('query').value.trim()); };
  el('clear').onclick = () => load(undefined, '');
  el('hidden').onchange = () => load(undefined, undefined, false, el('hidden').checked);
  el('refresh').onclick = () => load();
  el('more').onclick = () => load(undefined, undefined, true);
  el('new').onclick = () => mutate('createFile');
  el('new-folder').onclick = () => mutate('createFolder');
  el('reload').onclick = async () => { if (await discard()) await read(current.doc); };
  el('back').onclick = async () => {
    if (!await discard()) return;
    current.doc = null; current.notice = '';
    if (current.expected) current.expected.doc = current.expected.text = null;
    clearEditor(); error(); controls();
  };
  el('text').oninput = () => {
    current.notice = dirty() ? '有未保存的修改' : '';
    el('save').disabled = !current.online || !!current.pending || !dirty();
    el('state').textContent = current.online ? current.notice || '在线' : '设备已离线';
  };
  el('save').onclick = save;
  el('preview').onclick = () => {
    const show = el('markdown').hidden;
    el('markdown').replaceChildren();
    if (show) el('markdown').append(window.hakoWorkshopMarkdown.render(el('text').value));
    el('markdown').hidden = !show; el('field').hidden = show;
    el('preview').textContent = show ? '返回文本' : '预览';
  };
  window.addEventListener('beforeunload', event => {
    if (dirty() || current?.writing) { event.preventDefault(); event.returnValue = true; }
  });
  reset();
  return {supports, open, updateAgents, reset};
})();
