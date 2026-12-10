'use strict';
(() => {
  const escape = value => String(value).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  function device(html) {
    const source = html.replace(/<!--[\s\S]*?-->|<script\b[^>]*>[\s\S]*?<\/script\s*>/gi, '');
    const tags = [...source.matchAll(/<meta\b([^>]+)>/gi)].map(match => {
      const attrs = {};
      for (const attr of match[1].matchAll(/([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/g)) attrs[attr[1].toLowerCase()] = attr[2] ?? attr[3] ?? attr[4];
      return attrs;
    });
    const explicit = tags.filter(tag => tag.name?.toLowerCase() === 'hako-prototype-device').map(tag => tag.content?.trim().toLowerCase());
    if (explicit.length) return explicit.every(value => value === explicit[0]) && ['mobile', 'desktop'].includes(explicit[0]) ? explicit[0] : 'unknown';
    const hints = new Set();
    for (const tag of tags.filter(tag => tag.name?.toLowerCase() === 'viewport')) {
      const width = tag.content?.match(/(?:^|[,;\s])width\s*=\s*(\d+)(?:\s|,|;|$)/i)?.[1];
      if (width >= 300 && width <= 480) hints.add('mobile');
      if (width >= 900) hints.add('desktop');
    }
    // device-width and responsive breakpoints describe browser behavior, not
    // the intended device. Only a constrained root/phone canvas is a hint.
    for (const style of source.matchAll(/<style\b[^>]*>([\s\S]*?)<\/style\s*>/gi)) {
      for (const block of style[1].matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
        const selector = block[1].trim();
        if (!/(?:^|[,\s])(?:body|html|\.phone(?:-frame)?|\.iphone|\.mobile(?:-frame)?|#app)(?=[\s,.#:>+~]|$)/i.test(selector)) continue;
        const width = block[2].match(/(?:^|;)\s*(?:width|max-width)\s*:\s*(\d+(?:\.\d+)?)px\s*(?:!important\s*)?(?:;|$)/i)?.[1];
        const minWidth = block[2].match(/(?:^|;)\s*min-width\s*:\s*(\d+(?:\.\d+)?)px\s*(?:!important\s*)?(?:;|$)/i)?.[1];
        if (width >= 300 && width <= 480) hints.add('mobile');
        if (width >= 900 || minWidth >= 900) hints.add('desktop');
      }
    }
    return hints.size === 1 ? [...hints][0] : 'unknown';
  }
  function isolatedHTML(html) {
    return '<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; style-src \'unsafe-inline\'; img-src data:; form-action \'none\'; base-uri \'none\'">' + html;
  }
  function desktopHTML(html, title) {
    // Keep untrusted HTML inside a sandbox even in a separate browser tab.
    return '<!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; frame-src \'self\' blob:; style-src \'unsafe-inline\'; base-uri \'none\'; form-action \'none\'"><title>' + escape(title) + '</title><style>html,body{margin:0;width:100%;height:100%;overflow:hidden}iframe{display:block;border:0;width:100%;height:100%}</style></head><body><iframe title="' + escape(title) + '" sandbox="" referrerpolicy="no-referrer" srcdoc="' + escape(isolatedHTML(html)) + '"></iframe></body></html>';
  }
  window.hakoWorkshopPrototype = {device, isolatedHTML, desktopHTML};
})();
