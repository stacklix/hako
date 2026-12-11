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
  function mobileInput() {
    const cursor = 'url("data:image/svg+xml,%3Csvg xmlns=\'http://www.w3.org/2000/svg\' width=\'32\' height=\'32\'%3E%3Ccircle cx=\'16\' cy=\'16\' r=\'11\' fill=\'%23ffffff88\' stroke=\'%23253630\' stroke-width=\'2\'/%3E%3C/svg%3E") 16 16, crosshair';
    const style = document.createElement('style');
    style.textContent = 'html,body,body *{cursor:' + cursor + '!important}input,textarea,[contenteditable], [contenteditable] *{cursor:text!important}';
    document.head.append(style);
    let gesture = null, suppressClick = false;
    const editable = target => target.closest('input,textarea,select,[contenteditable]:not([contenteditable="false"])');
    function dispatch(event, phase) {
      const target = gesture.target;
      const pointer = new PointerEvent('pointer' + phase, {bubbles:true,cancelable:true,composed:true,
        pointerId:event.pointerId,pointerType:'touch',isPrimary:true,clientX:event.clientX,clientY:event.clientY,
        screenX:event.screenX,screenY:event.screenY,button:0,buttons:phase === 'up' || phase === 'cancel' ? 0 : 1,
        width:22,height:22,pressure:phase === 'up' || phase === 'cancel' ? 0 : 0.5});
      let allowed = target.dispatchEvent(pointer);
      const touch = new Touch({identifier:event.pointerId,target,clientX:event.clientX,clientY:event.clientY,
        screenX:event.screenX,screenY:event.screenY,pageX:event.pageX,pageY:event.pageY,radiusX:11,radiusY:11,force:0.5});
      const ended = phase === 'up' || phase === 'cancel';
      const type = {down:'touchstart',move:'touchmove',up:'touchend',cancel:'touchcancel'}[phase];
      allowed = target.dispatchEvent(new TouchEvent(type, {bubbles:true,cancelable:true,composed:true,
        touches:ended ? [] : [touch],targetTouches:ended ? [] : [touch],changedTouches:[touch]})) && allowed;
      return allowed;
    }
    function scroll(target, dx, dy) {
      for (let element = target; element; element = element.parentElement) {
        const style = getComputedStyle(element);
        if (style.touchAction === 'none') return;
        const root = element === document.scrollingElement;
        const left = element.scrollLeft, top = element.scrollTop;
        if ((root || /auto|scroll/.test(style.overflowY)) && style.touchAction !== 'pan-x') element.scrollTop -= dy;
        if ((root || /auto|scroll/.test(style.overflowX)) && style.touchAction !== 'pan-y') element.scrollLeft -= dx;
        if (element.scrollLeft !== left || element.scrollTop !== top || /contain|none/.test(style.overscrollBehavior)) return;
      }
    }
    for (const phase of ['down','move','up','cancel']) window.addEventListener('pointer' + phase, event => {
      if (!event.isTrusted || event.pointerType !== 'mouse') return;
      if (phase === 'down') {
        if (event.button !== 0 || editable(event.target)) return;
        suppressClick = false;
        gesture = {id:event.pointerId,target:event.target,x:event.clientX,y:event.clientY,startX:event.clientX,startY:event.clientY,moved:false};
        event.target.setPointerCapture(event.pointerId);
      }
      if (!gesture || gesture.id !== event.pointerId) return;
      event.preventDefault(); event.stopImmediatePropagation();
      const allowed = dispatch(event, phase);
      if (phase === 'down') gesture.allowScroll = allowed;
      if (phase === 'move') {
        if (Math.hypot(event.clientX - gesture.startX,event.clientY - gesture.startY) > 5) gesture.moved = true;
        if (gesture.moved && gesture.allowScroll && allowed) scroll(gesture.target,event.clientX - gesture.x,event.clientY - gesture.y);
        gesture.x = event.clientX; gesture.y = event.clientY;
      }
      if (phase === 'up' || phase === 'cancel') { suppressClick = gesture.moved || phase === 'cancel'; gesture = null; }
    }, {capture:true,passive:false});
    window.addEventListener('click', event => {
      if (suppressClick && event.isTrusted && event.detail) { event.preventDefault(); event.stopImmediatePropagation(); suppressClick = false; }
    }, true);
    window.addEventListener('blur', () => { gesture = null; });
  }
  function isolatedHTML(html, mobile = false) {
    const script = mobile ? " script-src 'unsafe-inline';" : '';
    return '<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src \'none\';' + script + ' style-src \'unsafe-inline\'; img-src data:; form-action \'none\'; base-uri \'none\'">' +
      (mobile ? '<script>(' + mobileInput.toString() + ')();</script>' : '') + html;
  }
  function desktopHTML(html, title) {
    // Keep untrusted HTML inside a sandbox even in a separate browser tab.
    return '<!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; frame-src \'self\' blob:; style-src \'unsafe-inline\'; base-uri \'none\'; form-action \'none\'"><title>' + escape(title) + '</title><style>html,body{margin:0;width:100%;height:100%;overflow:hidden}iframe{display:block;border:0;width:100%;height:100%}</style></head><body><iframe title="' + escape(title) + '" sandbox="" referrerpolicy="no-referrer" srcdoc="' + escape(isolatedHTML(html)) + '"></iframe></body></html>';
  }
  window.hakoWorkshopPrototype = {device, isolatedHTML, desktopHTML};
})();
