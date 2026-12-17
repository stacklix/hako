'use strict';
Object.assign(messages, { invalid_application_details:'请填写应用名称和有效的根地址：支持 HTTPS 或局域网 HTTP，不含路径、查询或片段。', too_many_applications:'最多支持 64 个应用。', application_not_found:'应用已不存在，请刷新列表。' });
let applicationsRefreshing = false, applicationsEpoch = 0;
let editingApplication = null, applicationListing = null;
function updateApplicationOIDCOptions() { $('application-oidc-options').hidden = !$('application-oidc').checked; }
$('application-oidc').addEventListener('change', updateApplicationOIDCOptions);
function resetApplications() {
  applicationsEpoch++; applicationsRefreshing = false;
  applicationListing = null;
  $('application-search').value = '';
  $('application-all').checked = true;
  $('application-dialog').close(); $('application-secret-dialog').close();
  $('application-configuration').value = ''; $('application-secret-title').textContent = '';
  $('application-list').replaceChildren(); $('application-error').hidden = true;
}
function showApplicationSecret(result) {
  $('application-secret-title').textContent = result.application.name + ' · ' + result.application.id;
  $('application-configuration').value = result.configuration;
  $('application-secret-dialog').showModal();
}
async function refreshApplications() {
  if (currentPage !== 'applications' || !csrf || applicationsRefreshing) return;
  applicationsRefreshing = true;
  const epoch = applicationsEpoch;
  try {
    const result = await api('applications');
    if (epoch !== applicationsEpoch) return;
    applicationListing = result;
    drawApplications();
  } catch (error) { if (epoch === applicationsEpoch) notice(error.message); }
  finally { if (epoch === applicationsEpoch) applicationsRefreshing = false; }
}
function configureApplication(app) {
  editingApplication = app.id; $('application-dialog-title').textContent = '配置应用权限';
  $('application-name').value = app.name; $('application-origin').value = app.origin;
  $('application-name').disabled = true; $('application-origin').disabled = true;
  $('application-qr').checked = app.qrEnabled;
  $('application-native').checked = app.nativeEnabled;
  $('application-calendar-write').checked = app.calendarWriteEnabled;
  $('application-market-write').checked = app.marketWriteEnabled;
  $('application-finance-monitor').checked = app.financeMonitorEnabled;
  $('application-database-read').checked = app.databaseReadEnabled;
  $('application-oidc').checked = !!app.oidc?.enabled;
  $('application-redirects').value = app.oidc?.redirectURIs.join('\n') || '';
  $('application-profile').checked = app.oidc?.scopes.includes('profile') ?? true;
  $('application-pkce').checked = app.oidc?.requirePKCE ?? true;
  $('application-auth').value = app.oidc?.authMethod || 'client_secret_basic';
  updateApplicationOIDCOptions();
  $('application-submit').textContent = '保存权限';
  $('application-revoke-warning').hidden = false;
  $('application-error').hidden = true; $('application-dialog').showModal();
}
function applicationConfiguration(app, issuer) {
  const lines = [
    'Issuer: ' + issuer, 'Client ID: ' + app.id,
    'QR Login: ' + app.qrEnabled, 'Native Authorization: ' + app.nativeEnabled,
    'Calendar Write: ' + app.calendarWriteEnabled, 'Market Write: ' + app.marketWriteEnabled,
    'Finance Monitor: ' + app.financeMonitorEnabled, 'Database Read: ' + app.databaseReadEnabled
  ];
  if (app.oidc) {
    lines.push('OIDC: ' + app.oidc.enabled, 'Redirect URIs: ' + app.oidc.redirectURIs.join(', '),
      'Scopes: ' + app.oidc.scopes.join(' '), 'Auth: ' + app.oidc.authMethod);
  } else {
    lines.push('OIDC 未配置');
  }
  return lines.join('\n');
}
function permissionTags(choices, fallback) {
  const tags = node('dd', undefined, 'permission-tags');
  const enabled = choices.filter(([allowed]) => allowed);
  if (!enabled.length) tags.textContent = fallback;
  for (const [, label] of enabled) tags.append(node('span', label));
  return tags;
}
function applicationCard(app, issuer) {
  const card = node('article', undefined, 'registry-card');
  const info = node('div');
  const heading = node('div', undefined, 'registry-heading');
  const identity = node('div');
  identity.append(node('h2', app.name), node('span', app.origin));
  heading.append(node('span', Array.from(app.name)[0].toUpperCase(), 'application-icon'), identity,
    node('span', app.enabled ? '已启用' : '已停用', app.enabled ? 'status active' : 'status'));
  const facts = node('dl', undefined, 'registry-facts');
  const id = node('dd');
  id.append(node('code', app.id));
  facts.append(
    node('dt', '应用 ID'), id,
    node('dt', '登录方式'), permissionTags([
      [app.qrEnabled, '扫码登录'], [app.nativeEnabled, '原生授权'], [app.oidc?.enabled, 'OIDC']
    ], '未开启'),
    node('dt', '数据权限'), permissionTags([
      [app.calendarWriteEnabled, '更新交易日历'], [app.marketWriteEnabled, '写入行情与汇率'], [app.financeMonitorEnabled, '金融监控'], [app.databaseReadEnabled, 'Sora 数据库只读查询']
    ], '默认读取')
  );
  info.append(heading, facts);
  const configuration = applicationConfiguration(app, issuer);
  const buttons = node('div', undefined, 'card-actions');
  buttons.append(action('配置应用权限', () => configureApplication(app)), action('复制接入信息', async () => {
    await navigator.clipboard.writeText(configuration);
    notice('接入信息已复制。', true);
  }));
  const details = node('details', undefined, 'registry-details');
  const management = node('div', undefined, 'card-actions');
  management.append(action(app.enabled ? '停用' : '启用', async () => {
    if (app.enabled && !await window.hakoDialogs.confirm('停用「' + app.name + '」？该应用的扫码请求和 Sora 登录授权将失效。', {title:'停用应用',confirmLabel:'停用',danger:true})) return;
    await api('applications/' + encodeURIComponent(app.id), 'PATCH', { enabled: !app.enabled });
    await refreshApplications(); notice(app.enabled ? '应用已停用。' : '应用已启用，旧授权不会恢复。', true);
  }), action('轮换 SK', async () => {
    if (!await window.hakoDialogs.confirm('为「' + app.name + '」生成新 SK？旧 SK、待登录请求和已签发的 Sora 授权将失效，请同步更新应用配置。', {title:'轮换应用 SK',confirmLabel:'轮换 SK',danger:true})) return;
    const result = await api('applications/' + encodeURIComponent(app.id) + '/rotate', 'POST', {});
    if (!csrf) return;
    showApplicationSecret(result); notice('SK 已轮换，请更新对应应用的配置并重启该应用。', true);
  }, 'danger'));
  details.append(node('summary', '更多'), node('p', '创建于 ' + date(app.createdAt), 'muted'),
    node('pre', configuration), management);
  card.append(info, buttons, details);
  return card;
}
function drawApplications() {
  if (!applicationListing) return;
  const {applications, issuer} = applicationListing;
  const enabled = applications.filter(app => app.enabled).length;
  $('application-count').textContent = applications.length;
  $('application-active-count').textContent = enabled;
  $('application-inactive-count').textContent = applications.length - enabled;
  if (!applications.length) {
    empty('application-list', '还没有应用。点击「创建应用」生成接入配置。');
    return;
  }
  const query = $('application-search').value.trim().toLowerCase();
  const visible = applications.filter(app => {
    if ($('application-active').checked && !app.enabled) return false;
    if ($('application-inactive').checked && app.enabled) return false;
    return [app.name, app.id, app.origin].some(value => value.toLowerCase().includes(query));
  });
  if (!visible.length) {
    empty('application-list', '没有符合条件的应用');
    return;
  }
  $('application-list').replaceChildren(...visible.map(app => applicationCard(app, issuer)));
}
$('application-filters').addEventListener('input', drawApplications);
$('applications-refresh').addEventListener('click', refreshApplications);
$('application-create').addEventListener('click', () => {
  editingApplication = null;
  $('application-revoke-warning').hidden = true;
  $('application-dialog-title').textContent = '创建应用';
  $('application-form').reset();
  updateApplicationOIDCOptions();
  $('application-name').disabled = false;
  $('application-origin').disabled = false;
  $('application-submit').textContent = '创建应用并生成 SK';
  $('application-error').hidden = true;
  $('application-dialog').showModal();
});
$('application-close').addEventListener('click', () => $('application-dialog').close());
$('application-secret-close').addEventListener('click', () => $('application-secret-dialog').close());
$('application-secret-dialog').addEventListener('close', () => { $('application-configuration').value = ''; $('application-secret-title').textContent = ''; });
$('application-secret-copy').addEventListener('click', async () => {
  try { await navigator.clipboard.writeText($('application-configuration').value); notice('配置已复制，请保存到对应应用的部署环境。', true); }
  catch { $('application-configuration').focus(); $('application-configuration').select(); notice('无法自动复制，请手动复制已选中的配置。'); }
});
$('application-form').addEventListener('submit', async event => {
  event.preventDefault(); const button = $('application-submit'); if (button.disabled) return;
  button.disabled = true; $('application-error').hidden = true;
  try {
    const oidc = { enabled: $('application-oidc').checked, redirectURIs: $('application-redirects').value.split(/\r?\n/).map(x => x.trim()).filter(Boolean), scopes: $('application-profile').checked ? ['openid','profile'] : ['openid'], requirePKCE: $('application-pkce').checked, authMethod: $('application-auth').value };
    const methods = { qrEnabled: $('application-qr').checked, nativeEnabled: $('application-native').checked, calendarWriteEnabled: $('application-calendar-write').checked, marketWriteEnabled: $('application-market-write').checked, financeMonitorEnabled: $('application-finance-monitor').checked, databaseReadEnabled: $('application-database-read').checked, ...((oidc.enabled || oidc.redirectURIs.length) ? { oidc } : {}) };
    const result = editingApplication
      ? await api('applications/' + encodeURIComponent(editingApplication), 'PATCH', methods)
      : await api('applications', 'POST', { name: $('application-name').value, origin: $('application-origin').value, ...methods });
    if (!csrf) return;
    $('application-dialog').close(); $('application-form').reset();
    if (result.clientSecret) showApplicationSecret(result); else notice('应用权限已更新，旧授权已失效。', true); await refreshApplications();
  } catch (error) { $('application-error').textContent = error.message; $('application-error').hidden = false; }
  finally { button.disabled = false; }
});
