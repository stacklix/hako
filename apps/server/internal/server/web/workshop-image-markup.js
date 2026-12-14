'use strict';
(() => {
  const colors = ['#f04452', '#f5b72c', '#3885ef', '#38a56c'];
  const clone = strokes => strokes.map(s => ({color:s.color, width:s.width, points:s.points.map(p => [...p])}));
  function valid(strokes) {
    return Array.isArray(strokes) && strokes.length <= 1000 && strokes.reduce((n,s) => n + (s.points?.length || 0), 0) <= 100000 &&
      strokes.every(s => colors.includes(s.color) && Number.isFinite(s.width) && s.width > 0 && s.width <= .1 &&
        Array.isArray(s.points) && s.points.length > 0 && s.points.every(p => Array.isArray(p) && p.length === 2 && p.every(n => Number.isFinite(n) && n >= 0 && n <= 1)));
  }
  class History {
    constructor(strokes = []) {
      if (!valid(strokes)) throw new Error('图片标注数据无效。');
      this.strokes = clone(strokes); this.undone = []; this.initial = JSON.stringify(this.strokes);
    }
    get dirty() { return JSON.stringify(this.strokes) !== this.initial; }
    get canUndo() { return this.strokes.length > 0; }
    get canRedo() { return this.undone.length > 0; }
    append(stroke) {
      const next = [...this.strokes,stroke];
      if (!valid(next)) throw new Error('标注内容过多，请撤销部分笔画后重试。');
      this.strokes = clone(next); this.undone = [];
    }
    undo() { if (this.canUndo) this.undone.push(this.strokes.pop()); }
    redo() { if (this.canRedo) this.strokes.push(this.undone.pop()); }
    snapshot() { return clone(this.strokes); }
  }
  async function createEditor(canvas, file, onChange) {
    const original = file.annotation?.original || file.blob;
    const history = new History(file.annotation?.strokes || []);
    const bitmap = await createImageBitmap(original);
    canvas.width = bitmap.width; canvas.height = bitmap.height;
    const context = canvas.getContext('2d');
    let color = colors[0], width = 6, active = null, disposed = false;
    const events = new AbortController();
    function paint(stroke) {
      const points = stroke.points, first = points[0]; if (!first) return;
      context.lineWidth = stroke.width * canvas.width;
      context.strokeStyle = stroke.color; context.fillStyle = stroke.color;
      context.lineCap = 'round'; context.lineJoin = 'round'; context.beginPath();
      if (points.length === 1) { context.arc(first[0] * canvas.width,first[1] * canvas.height,context.lineWidth/2,0,Math.PI*2); context.fill(); }
      else { context.moveTo(first[0]*canvas.width,first[1]*canvas.height); for (const p of points.slice(1)) context.lineTo(p[0]*canvas.width,p[1]*canvas.height); context.stroke(); }
    }
    function draw() {
      if (disposed) return;
      context.fillStyle = '#fff'; context.fillRect(0,0,canvas.width,canvas.height); context.drawImage(bitmap,0,0);
      history.strokes.forEach(paint); if (active) paint(active); onChange();
    }
    const point = e => { const r = canvas.getBoundingClientRect(); return [Math.max(0,Math.min(1,(e.clientX-r.left)/r.width)),Math.max(0,Math.min(1,(e.clientY-r.top)/r.height))]; };
    canvas.addEventListener('pointerdown', e => {
      if (disposed || active || e.button !== 0) return;
      e.preventDefault(); canvas.setPointerCapture(e.pointerId);
      active = {pointer:e.pointerId,color,width:Math.min(.1,width/canvas.getBoundingClientRect().width),points:[point(e)]}; draw();
    }, {signal:events.signal});
    canvas.addEventListener('pointermove', e => {
      if (!active || active.pointer !== e.pointerId) return;
      for (const item of e.getCoalescedEvents?.() || [e]) if (active.points.length < 100000) active.points.push(point(item));
      draw();
    }, {signal:events.signal});
    canvas.addEventListener('pointerup', e => {
      if (!active || active.pointer !== e.pointerId) return;
      const stroke = {color:active.color,width:active.width,points:active.points}; active = null;
      try { history.append(stroke); } catch (error) { onChange(error); }
      draw();
    }, {signal:events.signal});
    canvas.addEventListener('pointercancel', () => { active = null; draw(); }, {signal:events.signal});
    const editor = {
      get dirty() { return history.dirty; }, get drawing() { return active !== null; },
      get canUndo() { return history.canUndo; }, get canRedo() { return history.canRedo; },
      setBrush(nextColor,nextWidth) { if (colors.includes(nextColor)) color = nextColor; if (Number.isFinite(nextWidth)) width = Math.max(3,Math.min(14,nextWidth)); },
      undo() { if (!active) { history.undo(); draw(); } }, redo() { if (!active) { history.redo(); draw(); } },
      async export() {
        if (disposed || active) throw new Error('请先完成当前笔画。');
        let blob = original;
        if (history.strokes.length) for (const quality of [.9,.75,.6,.4]) {
          blob = await new Promise(resolve => canvas.toBlob(resolve,'image/jpeg',quality));
          if (disposed) throw new Error('图片预览已关闭。');
          if (blob && blob.size <= 2000000) break;
        }
        if (!blob || blob.size > 2000000) throw new Error('标注图片超过 2 MB，请减少标注后重试。');
        return {blob,annotation:{original,strokes:history.snapshot()}};
      },
      dispose() { disposed = true; active = null; events.abort(); bitmap.close(); canvas.width = canvas.height = 0; }
    };
    draw(); return editor;
  }
  const api = {History,valid,colors,createEditor};
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else window.hakoWorkshopImageMarkup = api;
})();
