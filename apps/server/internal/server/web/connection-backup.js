'use strict';
(() => {
  let generation = 0, active = null;
  const get = id => document.getElementById(id);
  const errors = {connection_backup_not_found:'后台还没有这份连接备份。', invalid_connection_backup:'加密备份格式无效。', invalid_backup_scope:'备份范围无效。', agent_not_found:'对应设备已不存在。'};
  function cancel() {
    generation++;
    active?.abort(); active = null;
  }
  function crypt(data, signal) {
    return new Promise((resolve, reject) => {
      if (!window.isSecureContext || !window.crypto?.subtle) return reject(new Error('请通过 HTTPS 打开后台后使用加密备份。'));
      const worker = new Worker('/consilium/connection-backup-worker.js');
      const finish = (error, result) => {
        clearTimeout(timer); signal.removeEventListener('abort', abort); worker.terminate();
        if (error) reject(error); else resolve(result);
      };
      const abort = () => finish(new DOMException('操作已取消', 'AbortError'));
      const timer = setTimeout(() => finish(new Error('加解密超时，请重试。')), 60000);
      signal.addEventListener('abort', abort, {once:true});
      worker.onmessage = ({data}) => finish(data.error ? new Error(data.error) : null, data.result);
      worker.onerror = event => { event.preventDefault(); finish(new Error('无法加载加密组件，请刷新页面后重试。')); };
      if (signal.aborted) abort(); else worker.postMessage(data);
    });
  }
  async function run({operation, kind, scope, snapshot, restore, current, status}) {
    if (active) return;
    const controller = new AbortController(), ticket = generation, session = csrf, owner = get('account').textContent;
    active = controller;
    const valid = () => !controller.signal.aborted && ticket === generation && session === csrf && owner === get('account').textContent && current();
    let password = null;
    try {
      const saving = operation === 'save';
      password = await window.hakoDialogs.password(saving
        ? '用本次密码加密当前连接并直接覆盖后台备份，不需要旧密码。请保存好密码，后台无法找回。'
        : '请输入保存这份备份时使用的密码。相同连接 ID 将直接覆盖，本地其他连接保留。',
      {title:saving ? '保存配置到后台' : '从后台拉取', confirmLabel:saving ? '加密并保存' : '解密并导入', confirmPassword:saving});
      if (password === null || !valid()) return;
      status(saving ? '正在加密连接配置…' : '正在读取后台备份…');
      const path = 'connection-backups/' + kind + '/' + encodeURIComponent(scope);
      if (saving) {
        const envelope = await crypt({operation:'encrypt', owner, kind, scope, password, payload:snapshot()}, controller.signal);
        password = null;
        if (!valid()) return;
        status('正在保存加密备份…');
        const saved = await api(path, 'PUT', envelope, false, controller.signal);
        if (valid()) status('已保存到后台 · ' + date(saved.updatedAt));
      } else {
        const saved = await api(path, 'GET', undefined, false, controller.signal);
        if (!valid()) return;
        status('正在解密连接配置…');
        const payload = await crypt({operation:'decrypt', owner, kind, scope, password, envelope:saved.envelope}, controller.signal);
        password = null;
        if (!valid()) return;
        const count = restore(payload);
        status('已导入 ' + count + ' 个连接 · 后台备份时间 ' + date(saved.updatedAt));
      }
    } catch (error) {
      if (valid()) status(errors[error.cause] || error.message);
    } finally {
      password = null;
      if (active === controller) active = null;
    }
  }
  window.addEventListener('pagehide', cancel);
  window.hakoConnectionBackup = {run, cancel};
})();
