'use strict';
(() => {
  // Marked 17.0.5 supplies CommonMark/GFM tokens. Build DOM from those tokens;
  // message HTML is never inserted into the document as markup.
  const decoder = document.createElement('textarea');
  function decode(value) {
    if (!/&(?:#\d+|#x[\da-f]+|[a-z][\da-z]*);/i.test(value)) return value;
    decoder.innerHTML = value.replace(/</g, '&lt;').replace(/>/g, '&gt;');
    return decoder.value;
  }
  function safeHref(value) {
    const href = decode(value || '').trim(), normalized = href.replace(/[\u0000-\u0020\u007f]/g, '');
    const scheme = normalized.match(/^([a-z][a-z\d+.-]*):/i);
    return scheme && !['http', 'https', 'mailto'].includes(scheme[1].toLowerCase()) ? null : href;
  }
  function link(token, image = false, depth = 0) {
    const href = safeHref(token.href), element = node(href === null ? 'span' : 'a');
    if (href !== null) {
      element.setAttribute('href', href);
      element.setAttribute('rel', 'noopener noreferrer');
      if (!href.startsWith('#')) element.setAttribute('target', '_blank');
      element.setAttribute('referrerpolicy', 'no-referrer');
    }
    if (token.title) element.title = decode(token.title);
    // Attachment images use the authenticated image loader. Markdown images are
    // explicit links, so reading a reply does not fetch an arbitrary remote URL.
    if (image) element.append(node('span', decode(token.text || '图片')));
    else inline(element, token.tokens, depth + 1);
    return element;
  }
  function inline(parent, tokens = [], depth = 0) {
    for (const token of tokens) {
      if (depth > 32) { parent.append(node('span', token.raw || token.text || '')); continue; }
      const tag = {strong:'strong', em:'em', del:'del'}[token.type];
      if (tag) {
        const element = node(tag); inline(element, token.tokens, depth + 1); parent.append(element);
      } else if (token.type === 'link' || token.type === 'image') parent.append(link(token, token.type === 'image', depth));
      else if (token.type === 'codespan') parent.append(node('code', token.text));
      else if (token.type === 'br') parent.append(node('br'));
      else if (token.type === 'checkbox') {
        const checkbox = node('input'); checkbox.type = 'checkbox'; checkbox.checked = token.checked; checkbox.disabled = true;
        checkbox.setAttribute('aria-label', token.checked ? '已完成' : '未完成'); parent.append(checkbox);
      } else if (token.tokens) inline(parent, token.tokens, depth + 1);
      else parent.append(node('span', token.type === 'html' ? token.text : decode(token.text || token.raw || '')));
    }
  }
  function table(token, depth) {
    const wrapper = node('div', undefined, 'workshop-markdown-table'), element = node('table'), head = node('thead'), body = node('tbody');
    function row(cells, heading) {
      const tr = node('tr');
      for (const cell of cells) {
        const td = node(heading ? 'th' : 'td');
        if (heading) td.setAttribute('scope', 'col');
        if (['left', 'center', 'right'].includes(cell.align)) td.setAttribute('data-align', cell.align);
        inline(td, cell.tokens, depth + 1); tr.append(td);
      }
      return tr;
    }
    head.append(row(token.header, true));
    for (const cells of token.rows) body.append(row(cells, false));
    element.append(head, body); wrapper.append(element); return wrapper;
  }
  function blocks(parent, tokens, depth = 0) {
    for (const token of tokens) {
      if (token.type === 'space' || token.type === 'def') continue;
      if (depth > 32) { parent.append(node('p', token.raw || token.text || '')); continue; }
      if (token.type === 'code') {
        const language = (token.lang || '').split(/\s/)[0].toLowerCase();
        if (['mermaid','flowchart'].includes(language)) {
          const fence = token.raw.match(/^ {0,3}(`{3,}|~{3,})/), body = token.raw.slice(token.raw.indexOf('\n') + 1).trimEnd();
          const complete = !!fence && new RegExp('(?:^|\\n) {0,3}' + fence[1][0] + '{' + fence[1].length + ',}[\\t ]*$').test(body);
          parent.append(window.hakoWorkshopDiagrams.render(token.text,complete)); continue;
        }
        const pre = node('pre'), code = node('code', token.text);
        if (token.lang) code.setAttribute('data-language', token.lang.split(/\s/)[0]);
        pre.append(code); parent.append(pre);
      } else if (token.type === 'list') {
        const list = node(token.ordered ? 'ol' : 'ul');
        if (token.ordered && token.start !== 1) list.setAttribute('start', String(token.start));
        for (const item of token.items) {
          const li = node('li'); if (item.task) li.className = 'workshop-markdown-task';
          blocks(li, item.tokens, depth + 1); list.append(li);
        }
        parent.append(list);
      } else if (token.type === 'blockquote') {
        const quote = node('blockquote'); blocks(quote, token.tokens, depth + 1); parent.append(quote);
      } else if (token.type === 'table') parent.append(table(token, depth));
      else if (token.type === 'hr') parent.append(node('hr'));
      else if (token.type === 'heading' || token.type === 'paragraph') {
        const element = node(token.type === 'heading' ? 'h' + token.depth : 'p');
        inline(element, token.tokens, depth + 1); parent.append(element);
      } else if (token.type === 'text' || token.type === 'checkbox') inline(parent, [token], depth + 1);
      else parent.append(node('p', token.text || token.raw || ''));
    }
  }
  window.hakoWorkshopMarkdown = {
    render(source) {
      const content = node('div', undefined, 'workshop-markdown');
      blocks(content, marked.lexer(source, {gfm:true, breaks:true}));
      return content;
    }
  };
})();
