'use strict';
(() => {
  const storageKey = 'hako.session-dock.v1', docks = [];
  let saved = {};
  try { saved = JSON.parse(localStorage.getItem(storageKey)) || {}; } catch {}
  const clamp = (value, min, max) => Math.max(min, Math.min(max, value));
  function persist() {
    const positions = Object.fromEntries(docks.map(dock => [dock.button.id, {side:dock.side, fraction:dock.fraction}]));
    try { localStorage.setItem(storageKey, JSON.stringify(positions)); } catch {}
  }
  function layout() {
    const occupied = {left:[], right:[]};
    for (const dock of docks) {
      const {button} = dock;
      if (button.hidden || dock.drag) continue;
      const height = button.offsetHeight, limit = Math.max(0, innerHeight - height);
      let top = clamp(dock.fraction * limit, 0, limit);
      const slots = occupied[dock.side];
      // Choose the closest free position when multiple session handles share an edge.
      const candidates = [top, 0, limit, ...slots.flatMap(slot => [slot.top - height - 12, slot.bottom + 12])];
      const free = candidates.filter(value => value >= 0 && value <= limit && slots.every(slot => value + height + 12 <= slot.top || value >= slot.bottom + 12));
      if (free.length) top = free.sort((a,b) => Math.abs(a-top) - Math.abs(b-top))[0];
      slots.push({top, bottom:top + height});
      button.dataset.side = dock.side;
      button.style.top = top + 'px';
      button.style.left = dock.side === 'left' ? '0px' : 'auto';
      button.style.right = dock.side === 'right' ? '0px' : 'auto';
    }
  }
  for (const button of document.querySelectorAll('[data-session-dock]')) {
    const position = saved[button.id];
    const dock = {button, side:position?.side === 'left' ? 'left' : 'right',
      fraction:Number.isFinite(position?.fraction) ? clamp(position.fraction, 0, 1) : .45 + docks.length * .1, drag:null, suppressClick:false};
    docks.push(dock);
    button.addEventListener('pointerdown', event => {
      if (event.button !== 0 || !event.isPrimary) return;
      const rect = button.getBoundingClientRect();
      dock.suppressClick = false;
      dock.drag = {id:event.pointerId, x:event.clientX, y:event.clientY, left:rect.left, top:rect.top, moved:false};
      button.setPointerCapture(event.pointerId);
      event.preventDefault();
    });
    button.addEventListener('pointermove', event => {
      const drag = dock.drag;
      if (!drag || drag.id !== event.pointerId) return;
      const dx = event.clientX - drag.x, dy = event.clientY - drag.y;
      if (!drag.moved && Math.hypot(dx,dy) < 6) return;
      drag.moved = true;
      button.classList.add('is-dragging');
      button.classList.remove('is-settling');
      button.style.right = 'auto';
      button.style.left = clamp(drag.left + dx, 0, Math.max(0, innerWidth - button.offsetWidth)) + 'px';
      button.style.top = clamp(drag.top + dy, 0, Math.max(0, innerHeight - button.offsetHeight)) + 'px';
    });
    function finish(event) {
      const drag = dock.drag;
      if (!drag || drag.id !== event.pointerId) return;
      dock.drag = null;
      if (drag.moved) {
        const rect = button.getBoundingClientRect();
        dock.side = rect.left + rect.width / 2 < innerWidth / 2 ? 'left' : 'right';
        dock.fraction = clamp(rect.top / Math.max(1, innerHeight - rect.height), 0, 1);
        dock.suppressClick = true;
        button.classList.add('is-settling');
      }
      button.classList.remove('is-dragging');
      if (button.hasPointerCapture(event.pointerId)) button.releasePointerCapture(event.pointerId);
      layout();
      if (drag.moved) persist();
    }
    for (const type of ['pointerup','pointercancel','lostpointercapture']) button.addEventListener(type, finish);
    button.addEventListener('click', event => {
      if (dock.suppressClick && event.detail !== 0) { event.preventDefault(); event.stopImmediatePropagation(); dock.suppressClick = false; }
    }, true);
    button.addEventListener('pointerleave', () => button.classList.remove('is-settling'));
    button.addEventListener('focus', () => button.classList.remove('is-settling'));
    new MutationObserver(layout).observe(button, {attributes:true, attributeFilter:['hidden']});
    new ResizeObserver(layout).observe(button);
  }
  window.addEventListener('resize', layout);
  layout();
})();
