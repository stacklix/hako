'use strict';
(() => {
  const storageKey = 'hako.workshop.connection.v1', additionalKey = 'hako.workshop.connections.additional.v1', selectedKey = 'hako.workshop.selected.v1';
  let profile = null, identity = '', revision = 0, authFailure = null;
  const identities = new Map();
  const active = new Set();
  function normalize(value) {
    const url = new URL(value.address.trim());
    if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash || url.pathname.split('/').some(part => ['.', '..'].includes(decodeURIComponent(part)))) throw new Error('请填写不含账号、查询参数的 HTTPS 地址。');
    if (!/^[A-Za-z0-9_-]{1,128}$/.test(value.appId.trim()) || !value.token || value.token.length > 4096 || /[\r\n\x00]/.test(value.token)) throw new Error('请填写有效的 App ID 和 Token。');
    url.pathname = url.pathname.replace(/\/+$/, '') + '/';
    return {id:value.id || crypto.randomUUID(), name:value.name.trim() || url.host, address:url.href, appId:value.appId.trim(), token:value.token};
  }
  function list() {
    const primary = localStorage.getItem(storageKey), raw = localStorage.getItem(additionalKey);
    const extra = raw ? JSON.parse(raw) : [];
    if (!Array.isArray(extra)) throw new Error('本地连接列表格式无效。');
    return [...(primary ? [JSON.parse(primary)] : []), ...extra].map(normalize);
  }
  function load() {
    const values = list(), id = localStorage.getItem(selectedKey);
    return values.find(item => item.id === id) || values[0] || null;
  }
  function select(id) {
    if (!list().some(item => item.id === id)) throw new Error('所选连接不存在。');
    if (profile?.id !== id) close();
    localStorage.setItem(selectedKey, id);
  }
  function save(value) {
    const config = normalize(value), values = list(), primary = localStorage.getItem(storageKey);
    if (!primary || JSON.parse(primary).id === config.id) localStorage.setItem(storageKey, JSON.stringify(config));
    else {
      const extras = values.filter(item => item.id !== JSON.parse(primary).id && item.id !== config.id);
      extras.push(config); localStorage.setItem(additionalKey, JSON.stringify(extras));
    }
    identities.delete(config.id); close(); localStorage.setItem(selectedKey, config.id); return config;
  }
  function forget(id) {
    const current = load(); id ||= current?.id; if (!id) return;
    const values = list(), removed = values.find(item => item.id === id);
    if (removed && !values.some(item => item.id !== id && pairingKey(item) === pairingKey(removed))) localStorage.removeItem(pairingKey(removed));
    const primary = localStorage.getItem(storageKey);
    if (primary && JSON.parse(primary).id === id) localStorage.removeItem(storageKey);
    else localStorage.setItem(additionalKey, JSON.stringify(list().filter(item => item.id !== id && (!primary || item.id !== JSON.parse(primary).id))));
    identities.delete(id); if (profile?.id === id) close();
    if (localStorage.getItem(selectedKey) === id) localStorage.removeItem(selectedKey);
  }
  function close() {
    revision++; identity = ''; profile = null; authFailure = null;
    for (const controller of active) controller.abort();
    active.clear();
  }
  function exportBackup() {
    return {version:1, connections:list(), defaultID:load()?.id || null};
  }
  function importBackup(value) {
    if (!value || value.version !== 1 || !Array.isArray(value.connections) || value.connections.length > 128) throw new Error('工坊备份格式无效。');
    const incoming = value.connections.map(item => {
      if (!item || typeof item.id !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(item.id)) throw new Error('工坊备份连接 ID 无效。');
      return normalize(item);
    });
    if (new Set(incoming.map(x => x.id)).size !== incoming.length || (value.defaultID !== null && !incoming.some(x => x.id === value.defaultID))) throw new Error('工坊备份格式无效。');
    const merged = new Map(list().map(item => [item.id, item]));
    for (const item of incoming) merged.set(item.id, item);
    if (merged.size > 128) throw new Error('工坊连接最多导入 128 个。');
    const values = [...merged.values()], selected = value.defaultID || load()?.id || values[0]?.id || null;
    const before = new Map([storageKey, additionalKey, selectedKey].map(key => [key, localStorage.getItem(key)]));
    try {
      if (values.length) localStorage.setItem(storageKey, JSON.stringify(values[0])); else localStorage.removeItem(storageKey);
      localStorage.setItem(additionalKey, JSON.stringify(values.slice(1)));
      if (selected) localStorage.setItem(selectedKey, selected); else localStorage.removeItem(selectedKey);
    } catch (error) {
      for (const [key, raw] of before) { if (raw === null || raw === undefined) localStorage.removeItem(key); else localStorage.setItem(key, raw); }
      throw error;
    }
    identities.clear(); close();
    return incoming.length;
  }
  const utf8 = text => new TextEncoder().encode(text);
  const hex = bytes => Array.from(new Uint8Array(bytes), n => n.toString(16).padStart(2, '0')).join('').toUpperCase();
  const grantID = async key => hex(await crypto.subtle.digest('SHA-256', Uint8Array.from(key.match(/../g), part => parseInt(part, 16)))).slice(0, 32);
  const pairingKey = config => 'hako.workshop.grant.v1.' + JSON.stringify([config.address, config.appId]);
  function grant(config) {
    const value = JSON.parse(localStorage.getItem(pairingKey(config)) || 'null');
    if (!value?.computerId || !/^[A-F0-9]{64}$/.test(value.key)) throw new Error('请在连接设置中输入 Kage 的工坊网页配对码。');
    return value;
  }
  async function mac(key, text) {
    const bytes = Uint8Array.from(key.match(/../g), part => parseInt(part, 16));
    const secret = await crypto.subtle.importKey('raw', bytes, {name:'HMAC', hash:'SHA-256'}, false, ['sign']);
    return hex(await crypto.subtle.sign('HMAC', secret, utf8(text)));
  }
  async function pair(value, input) {
    const config = normalize(value), code = input.replace(/[-\s]/g, '').toUpperCase();
    if (!code) { grant(config); return; }
    if (!/^[A-Z0-9]{8}$/.test(code)) throw new Error('请输入 8 位大写字母和数字组成的工坊网页配对码，如 ABCD-1234。');
    const key = hex(await crypto.subtle.digest('SHA-256', utf8('hako-workshop-v1:' + code)));
    const {data, nonce} = await request(config, 'workshop/v1/pair', {method:'POST'}, false, key);
    const {computerId, grant: wrapped, proof} = JSON.parse(new TextDecoder().decode(data));
    if (!computerId || typeof computerId !== 'string' || typeof wrapped !== 'string' || !/^[A-F0-9]{120}$/.test(wrapped) ||
        await mac(key, ['paired', nonce, computerId, wrapped].join('\n')) !== proof)
      throw new Error('无法验证工坊配对回执，请重新配对。');
    let material;
    try {
      const envelope = Uint8Array.from(wrapped.match(/../g), part => parseInt(part, 16));
      const secret = await crypto.subtle.importKey('raw', Uint8Array.from(key.match(/../g), part => parseInt(part, 16)), {name:'AES-GCM'}, false, ['decrypt']);
      material = hex(await crypto.subtle.decrypt({name:'AES-GCM', iv:envelope.slice(0,12),
        additionalData:utf8('hako-agent-lan-v1:workshop-pair:' + nonce + ':' + computerId)}, secret, envelope.slice(12)));
    } catch { throw new Error('无法验证工坊配对回执，请重新配对。'); }
    if (!/^[A-F0-9]{64}$/.test(material)) throw new Error('工坊授权无效，请重新配对。');
    localStorage.setItem(pairingKey(config), JSON.stringify({computerId, key:material}));
  }
  async function request(config, path, options = {}, streaming = false, pairKey = null) {
    const controller = new AbortController(), version = revision;
    active.add(controller);
    const timeout = setTimeout(() => controller.abort(), 20000);
    try {
      const headers = {'X-App-Id':config.appId, 'X-App-Token':config.token, ...options.headers};
      const {key, computerId} = pairKey ? {key:pairKey, computerId:''} : grant(config);
      if (profile === config && identity && identity !== computerId) throw new Error('工坊配对已更换，请重新连接。');
      headers['X-Workshop-Grant'] = await grantID(key);
      if (computerId) headers['X-Workshop-Computer-Id'] = computerId;
      if (typeof options.body === 'string') headers['X-Content-SHA256'] = hex(await crypto.subtle.digest('SHA-256', utf8(options.body)));
      const nonce = Date.now() + '.' + crypto.randomUUID();
      const message = ['workshop-v1', nonce, options.method || 'GET', '/' + path, computerId, headers['X-Content-SHA256'] || '', location.origin].join('\n');
      headers['X-Workshop-Auth'] = nonce + '.' + await mac(key, message);
      const url = new URL(path, config.address);
      if (config === profile && authFailure) throw authFailure;
      const response = await fetch(url, {...options, headers, signal:controller.signal, credentials:'omit', redirect:'error', cache:'no-store', referrerPolicy:'no-referrer'});
      if (version !== revision) throw new Error('工坊连接已更换。');
      if (response.status === 401 || response.status === 403) {
        const failure = new Error(`工坊认证失败（HTTP ${response.status}），请检查网页配对、系统时间、App ID、Token 和允许的网页来源。`);
        failure.status = response.status;
        // Testing or pairing a draft must not suspend the active connection.
        if (config === profile && !authFailure) {
          authFailure = failure;
          window.hakoWorkshopConnection.onAuthFailure?.(config.id, failure);
        }
        throw failure;
      }
      if (!response.ok) throw new Error(`工坊返回 HTTP ${response.status}。`);
      if (streaming) return {response, controller, done:() => active.delete(controller)};
      const data = await response.arrayBuffer();
      if (version !== revision) throw new Error('工坊连接已更换。');
      return {response, data, nonce};
    } catch (error) {
      active.delete(controller);
      if (error instanceof TypeError || controller.signal.aborted) throw new Error('无法连接工坊，请检查地址、Token、网络、Agent 版本及 Caddy 的“允许的网页来源”设置。');
      throw error;
    } finally {
      clearTimeout(timeout);
      if (!streaming || controller.signal.aborted) active.delete(controller);
    }
  }
  async function json(config, path, data) {
    const result = await request(config, path, {method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify(data)});
    let frame;
    try { frame = JSON.parse(new TextDecoder().decode(result.data)); } catch { throw new Error('此地址未返回工坊响应，请确认 Caddy 上游指向工坊端口。'); }
    if (frame.kind === 'failure') throw new Error(frame.error?.message || '工坊请求失败。', {cause:frame.error?.code});
    if (frame.kind !== 'result' || frame.id !== data.id) throw new Error('工坊响应与请求不匹配。');
    return frame.result;
  }
  async function handshake(config, userInitiated = false) {
    const result = await json(config, 'workshop/v1/browser', {id:crypto.randomUUID(), method:'connection.open', params:{}, userInitiated});
    if (result?.protocol !== 'hako.workshop/1' || typeof result.computerId !== 'string' || !result.computerId) throw new Error('此地址不支持网页工坊直连，请更新 Agent。');
    if (result.computerId !== grant(config).computerId) throw new Error('此地址对应的执行电脑已改变，请重新配对。');
    return result;
  }
  function current(pc) {
    if (authFailure) throw authFailure;
    if (!profile || profile.id !== pc || !identity) throw new Error('请先配置并连接执行电脑。');
    return profile;
  }
  window.hakoWorkshopConnection = {
    get authFailure() { return authFailure; },
    async browserID(value) { return (await grantID(grant(normalize(value)).key)).slice(0, 8); },
    pair, normalize, list, load, select, save, forget, close, exportBackup, importBackup,
    test:async value => handshake(normalize(value), true),
    async connect() {
      if (!profile) profile = load();
      if (!profile) return [];
      const config = profile, version = revision;
      let failure = '';
      try {
        if (authFailure) throw authFailure;
        const result = await handshake(config);
        if (config !== profile || version !== revision) throw new Error('工坊连接已更换。');
        if (authFailure) throw authFailure;
        const previous = identities.get(config.id);
        if (previous && previous !== result.computerId) throw new Error('此地址对应的执行电脑已改变，请重新保存连接。');
        identity = result.computerId; identities.set(config.id, identity);
      } catch (error) {
        if (config !== profile || version !== revision) throw error;
        failure = error.message; identity = '';
      }
      return list().map(item => ({id:item.id, name:item.name, online:item.id === config.id && !failure,
        checked:item.id === config.id, selected:item.id === config.id, ...(item.id === config.id && failure ? {error:failure} : {})}));
    },
    call(pc, method, params, userInitiated = false) {
      return json(current(pc), 'workshop/v1/browser', {id:crypto.randomUUID(), method, params, userInitiated});
    },
    async upload(pc, file) {
      const bytes = await file.blob.arrayBuffer();
      const digest = [...new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))].map(value => value.toString(16).padStart(2, '0')).join('');
      const result = await request(current(pc), 'workshop/v1/images/' + encodeURIComponent(file.id), {method:'PUT', headers:{'Content-Type':'image/jpeg', 'X-Content-SHA256':digest}, body:bytes});
      const value = JSON.parse(new TextDecoder().decode(result.data));
      if (value.error) throw new Error(value.error.message || '图片上传失败。');
      return file.id;
    },
    async artifact(pc, thread, id) {
      const {data} = await request(current(pc), 'workshop/v1/artifacts/' + [thread, id].map(encodeURIComponent).join('/'));
      if (data.byteLength > 2 * 1024 * 1024) throw new Error('原型文件过大。');
      return new Blob([data], {type:'text/html'});
    },
    watchNotifications(pc) { return this.watch(pc, null, 0); },
    watch(pc, operationId, cursor) {
      const config = current(pc), source = {closed:false, close() { this.closed = true; this.controller?.abort(); }};
      void (async () => {
        let result, watchdog;
        try {
          result = await request(config, 'workshop/v1/browser/events', {method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify(operationId === null ? {notifications:true} : {operationId, cursor})}, true);
          source.controller = result.controller;
          if (source.closed) { result.controller.abort(); return; }
          if (!result.response.headers.get('Content-Type')?.startsWith('text/event-stream')) throw new Error('工坊事件流格式不正确。');
          const reader = result.response.body.getReader(), decoder = new TextDecoder();
          let buffer = '';
          while (!source.closed) {
            watchdog = setTimeout(() => result.controller.abort(), 45000);
            const {value, done} = await reader.read(); clearTimeout(watchdog);
            if (source.closed) return;
            if (done) throw new Error('工坊事件连接已断开。');
            buffer += decoder.decode(value, {stream:true});
            if (buffer.length > 256 * 1024) throw new Error('工坊事件过大。');
            let end;
            while ((end = buffer.indexOf('\n\n')) >= 0) {
              const lines = buffer.slice(0, end).split('\n'); buffer = buffer.slice(end + 2);
              const data = lines.filter(line => line.startsWith('data:')).map(line => line.slice(5).trimStart()).join('\n');
              if (data && !source.closed) source.onmessage?.({data});
            }
          }
        } catch (error) { if (!source.closed) source.onerror?.(error); }
        finally { clearTimeout(watchdog); result?.controller.abort(); result?.done(); }
      })();
      return source;
    }
  };
})();
