// Sora UI development proxy. The upstream is the real backend.
const http = require('node:http');
const https = require('node:https');
const fs = require('node:fs');
const path = require('node:path');

const upstream = new URL(process.env.SORA_DEV_UPSTREAM || '');
if (upstream.protocol !== 'https:' || upstream.username || upstream.password || upstream.pathname !== '/' || upstream.search || upstream.hash) throw new Error('SORA_DEV_UPSTREAM must be an HTTPS origin');
const port = Number(process.env.SORA_DEV_PORT);
if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('SORA_DEV_PORT is required');
const preview = new URL(process.env.SORA_DEV_ORIGIN || '');
if (!['http:', 'https:'].includes(preview.protocol) || preview.username || preview.password || preview.pathname !== '/' || preview.search || preview.hash) throw new Error('SORA_DEV_ORIGIN must be an HTTP(S) origin');
const localOrigin = preview.origin;
const bind = process.env.SORA_DEV_BIND || preview.hostname;
const origins = new Set([localOrigin, ...(process.env.SORA_DEV_ORIGINS || '').split(',').filter(Boolean)]);
const web = path.join(__dirname, '..', 'internal', 'server', 'web');
const assets = new Map([
  ['app.js', 'text/javascript'], ['applications.js', 'text/javascript'], ['investment.js', 'text/javascript'],
  ['system-data.js', 'text/javascript'], ['system-data.css', 'text/css'], ['style.css', 'text/css'],
  ['workshop.js', 'text/javascript'], ['workshop-commands.js', 'text/javascript'],
  ['marked.js', 'text/javascript'], ['workshop-markdown.js', 'text/javascript'],
  ['workshop-connection.js', 'text/javascript'], ['workshop.css', 'text/css'], ['sora-logo.svg', 'image/svg+xml']
]);
const page = /^\/consilium\/(?:|agents|applications|system|system\/data|workshop|investment(?:\/(?:overview|accounts|watchlist|balance-sheet))?|notifications(?:\/(?:overview|channels|bots|messages|webhooks|settings))?)$/;
const server = http.createServer((req, res) => {
  const origin = [...origins].find(value => new URL(value).host === req.headers.host && (!req.headers.origin || req.headers.origin === value));
  if (!origin || req.headers['sec-fetch-site'] === 'cross-site') {
    res.writeHead(403).end(); return;
  }
  const url = new URL(req.url, localOrigin);
  if (req.method === 'GET' && url.pathname.startsWith('/consilium/notifications-ui/')) {
    const name = url.pathname.slice('/consilium/notifications-ui/'.length) || 'index.html';
    if (!/^(?:index\.html|favicon\.svg|assets\/[A-Za-z0-9_.-]+\.(?:js|css))$/.test(name)) { res.writeHead(404).end(); return; }
    const root = path.join(__dirname, '..', 'web', 'notifications', 'dist', 'web');
    const type = name.endsWith('.html') ? 'text/html' : name.endsWith('.css') ? 'text/css' : name.endsWith('.svg') ? 'image/svg+xml' : 'text/javascript';
    const stream = fs.createReadStream(path.join(root, name));
    stream.on('error', () => { if (!res.headersSent) res.writeHead(404); res.end(); });
    stream.once('open', () => { res.writeHead(200, {'Content-Type':type + '; charset=utf-8', 'Cache-Control':'no-store', 'X-Content-Type-Options':'nosniff'}); stream.pipe(res); });
    return;
  }
  let file;
  if (req.method === 'GET' && page.test(url.pathname)) file = 'index.html';
  else if (req.method === 'GET' && url.pathname.startsWith('/consilium/') && assets.has(url.pathname.slice('/consilium/'.length))) file = url.pathname.slice('/consilium/'.length);
  if (file) {
    res.writeHead(200, {'Content-Type': (file === 'index.html' ? 'text/html' : assets.get(file)) + '; charset=utf-8', 'Cache-Control':'no-store', 'Content-Security-Policy': "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self' https:; img-src 'self' blob: data:; frame-src 'self' blob:; base-uri 'none'; frame-ancestors 'none'; form-action 'self'", 'X-Content-Type-Options':'nosniff'});
    fs.createReadStream(path.join(web, file)).on('error', () => res.destroy()).pipe(res); return;
  }
  const headers = {...req.headers, host:upstream.host};
  if (headers.origin) headers.origin = upstream.origin;
  if (headers.referer?.startsWith(origin + '/')) headers.referer = upstream.origin + headers.referer.slice(origin.length);
  const proxy = https.request(new URL(req.url, upstream), {method:req.method, headers}, response => {
    const outgoing = {...response.headers, 'cache-control':'no-store'};
    if (outgoing.location?.startsWith(upstream.origin + '/')) outgoing.location = origin + outgoing.location.slice(upstream.origin.length);
    res.writeHead(response.statusCode, outgoing); response.pipe(res);
  });
  proxy.on('error', () => { if (!res.headersSent) res.writeHead(502, {'Content-Type':'text/plain; charset=utf-8'}); res.end('无法连接 Sora 正式后台'); });
  req.on('aborted', () => proxy.destroy());
  res.on('close', () => { if (!res.writableFinished) proxy.destroy(); });
  req.pipe(proxy);
});
server.listen(port, bind, () => console.log(`Sora UI: ${localOrigin}/consilium/`));
