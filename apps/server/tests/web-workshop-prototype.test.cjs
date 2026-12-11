const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');
const context = vm.createContext({window:{}});
vm.runInContext(readFileSync(new URL('../internal/server/web/workshop-prototype.js', `file://${__filename}`), 'utf8'), context);
const preview = context.window.hakoWorkshopPrototype;

test('prototype device detection prefers explicit metadata and does not mistake a responsive viewport for mobile', () => {
  assert.equal(preview.device('<meta name="hako-prototype-device" content="mobile">'), 'mobile');
  assert.equal(preview.device("<META CONTENT='DESKTOP' NAME='HAKO-PROTOTYPE-DEVICE'><style>body{width:390px}</style>"), 'desktop');
  assert.equal(preview.device('<meta name=viewport content="width=device-width,initial-scale=1"><style>@media(max-width:600px){.card{width:100%}}</style>'), 'unknown');
  assert.equal(preview.device('<style>body {max-width: 390px; margin:auto}</style>'), 'mobile');
  assert.equal(preview.device('<style>.phone-frame{width: 414px}</style>'), 'mobile');
  assert.equal(preview.device('<style>body{min-width: 1100px}</style>'), 'desktop');
  assert.equal(preview.device('<meta name="viewport" content="width=1280">'), 'desktop');
  assert.equal(preview.device('<style>body{min-width:1100px}.phone{width:390px}</style>'), 'unknown');
  assert.equal(preview.device('<meta name="hako-prototype-device" content="mobile"><meta name="hako-prototype-device" content="desktop">'), 'unknown');
  assert.equal(preview.device('<!--<meta name="hako-prototype-device" content="mobile">--><script>const x=`<meta name="hako-prototype-device" content="desktop">`</script>'), 'unknown');
});

test('desktop preview wraps the full document in a sandbox and escapes both HTML and titles', () => {
  const html = '<h1>Example</h1><script>parent.test=true</script><iframe src="external"></iframe>';
  const desktop = preview.desktopHTML(html, '</title><script>attack()</script>');
  assert.match(desktop, /<iframe[^>]*sandbox=""[^>]*referrerpolicy="no-referrer"/);
  assert.match(desktop, /srcdoc="&lt;!doctype html&gt;&lt;meta/);
  assert.doesNotMatch(desktop, /<script>/);
  assert.match(desktop, /&lt;\/title&gt;&lt;script&gt;attack/);
  assert.match(preview.isolatedHTML(html), /default-src 'none'.*form-action 'none'/);
  assert.match(preview.isolatedHTML(html), /^<!doctype html><meta charset="utf-8">/);
});

test('mobile preview enables inline interaction in its isolated document and includes touch emulation', () => {
  const html = preview.isolatedHTML('<button onclick="this.textContent=\'clicked\'">Tap</button>',true);
  assert.match(html,/default-src 'none'; script-src 'unsafe-inline'/);
  assert.doesNotMatch(html,/allow-same-origin|connect-src|unsafe-eval/);
  assert.match(html,/new TouchEvent/);
  assert.match(html,/pointerType:'touch'/);
  assert.match(html,/cursor:/);
});
