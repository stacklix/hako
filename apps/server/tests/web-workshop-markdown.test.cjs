const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');

function renderer(diagrams = []) {
  const node = (tag, textContent, className) => ({tag, textContent, className, children:[], attributes:{},
    append(...items) { this.children.push(...items); }, setAttribute(key, value) { this.attributes[key] = value; }});
  const context = vm.createContext({window:{hakoWorkshopDiagrams:{render(source,complete){diagrams.push({source,complete});return node('figure',source,'workshop-diagram');}}}, node, document:{createElement:tag => node(tag)}});
  for (const script of ['marked.js', 'workshop-markdown.js']) {
    vm.runInContext(readFileSync(new URL('../internal/server/web/' + script, `file://${__filename}`), 'utf8'), context);
  }
  return context.window.hakoWorkshopMarkdown.render;
}
function all(element, tag) { return [...(element.tag === tag ? [element] : []), ...element.children.flatMap(child => all(child, tag))]; }
function text(element) { return (element.textContent || '') + element.children.map(text).join(''); }

test('assistant markdown renders headings, nested emphasis, lists, quotes, code and links', () => {
  const render = renderer(), content = render('# 标题\n\n**加粗和 *斜体***，~~删除~~，`fetch`。\n\n- 第一项\n  - 子项\n\n3. 第三项\n4. 第四项\n\n> 引用\n\n```js\nconst value = "<safe>";\n```\n\n[说明](https://docs.example.test/path "文档")');
  assert.equal(text(all(content, 'h1')[0]), '标题');
  assert.equal(text(all(content, 'strong')[0]), '加粗和 斜体');
  assert.equal(text(all(content, 'em')[0]), '斜体');
  assert.equal(text(all(content, 'del')[0]), '删除');
  assert.equal(all(content, 'ul').length, 2);
  assert.equal(all(content, 'ol')[0].attributes.start, '3');
  assert.equal(text(all(content, 'blockquote')[0]), '引用');
  assert.equal(text(all(content, 'pre')[0]), 'const value = "<safe>";');
  assert.equal(all(content, 'pre')[0].children[0].attributes['data-language'], 'js');
  const [link] = all(content, 'a');
  assert.equal(link.attributes.href, 'https://docs.example.test/path');
  assert.equal(link.attributes.rel, 'noopener noreferrer');
  assert.equal(link.attributes.target, '_blank');
});

test('GFM tables and task lists retain their structure without editable controls', () => {
  const content = renderer()('| 功能 | 状态 |\n| :--- | ---: |\n| **渲染** | 已完成 |\n\n- [x] 完成项\n- [ ] 待办项\n\n第一行\n第二行');
  assert.equal(all(content, 'table').length, 1);
  assert.equal(all(content, 'th').length, 2);
  assert.equal(all(content, 'td')[1].attributes['data-align'], 'right');
  const checks = all(content, 'input');
  assert.deepEqual(checks.map(item => [item.checked,item.disabled]), [[true,true],[false,true]]);
  assert.equal(all(content, 'br').length, 1);
});

test('HTML is literal text, executable URL schemes are inert, and images do not load remotely', () => {
  const source = '<script>alert(1)</script>\n\n<img src=x onerror=alert(1)>\n\n[坏链接](javascript:alert%281%29) [数据](data:text/html,evil) [文件](file:///private) [好链接](https://safe.example.test/)\n\n![图片说明](https://images.example.test/picture.png)';
  const content = renderer()(source);
  assert.equal(all(content, 'script').length, 0);
  assert.equal(all(content, 'img').length, 0);
  assert.ok(text(content).includes('<script>alert(1)</script>'));
  assert.deepEqual(all(content, 'a').map(item => item.attributes.href), ['https://safe.example.test/','https://images.example.test/picture.png']);
});

test('partial streaming markdown renders unfinished fences and updates to complete syntax', () => {
  const render = renderer();
  assert.ok(text(render('正在 **处')).includes('正在 **处'));
  const partial = render('```ts\nconst value = 1;');
  assert.equal(text(all(partial, 'pre')[0]), 'const value = 1;');
  const complete = render('```ts\nconst value = 1;\n```\n\n**完成**');
  assert.equal(all(complete, 'pre').length, 1);
  assert.equal(text(all(complete, 'strong')[0]), '完成');
  assert.equal(text(all(render('`&amp;`'), 'code')[0]), '&amp;', 'Code preserves literal entity spelling');
});

test('reference links resolve without displaying their definitions as message text', () => {
  const content = renderer()('[ref]: /help\n\n[查看说明][ref]');
  assert.equal(content.children.length, 1);
  assert.equal(text(content), '查看说明');
  assert.equal(all(content, 'a')[0].attributes.href, '/help');
});

test('Mermaid and flowchart fences render diagrams after completion while partial streams keep waiting', () => {
  const diagrams=[],render=renderer(diagrams);
  const complete=render('```mermaid\nflowchart TD\n A[开始] --> B[完成]\n```');
  assert.equal(all(complete,'figure').length,1);
  assert.equal(diagrams[0].complete,true);
  render('```flowchart\nflowchart LR\n A --> B\n```');
  assert.equal(diagrams[1].complete,true);
  render('```mermaid\nflowchart TD\n A -->');
  assert.equal(diagrams[2].complete,false);
  render('~~~~mermaid\nsequenceDiagram\n A->>B: 消息\n~~~~');
  assert.equal(diagrams[3].complete,true);
  render('````mermaid\nflowchart TD\n A --> B\n```');
  assert.equal(diagrams[4].complete,false,'The closing fence must match the opening length');
  assert.equal(diagrams.length,5);
  assert.equal(all(render('```js\nflowchart\n```'),'figure').length,0);
});

test('the parser and renderer are local assets loaded before workshop messages', () => {
  const html = readFileSync(new URL('../internal/server/web/index.html', `file://${__filename}`), 'utf8');
  const parser = html.indexOf('src="/consilium/marked.js"'), renderer = html.indexOf('src="/consilium/workshop-markdown.js"');
  assert.ok(parser >= 0 && parser < renderer && renderer < html.indexOf('src="/consilium/workshop.js"'));
});
