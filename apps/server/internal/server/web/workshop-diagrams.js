'use strict';
(() => {
  const cache = new Map(), maximum = 20000;
  let loading = null, queue = Promise.resolve(), sequence = 0;
  function library() {
    if (loading) return loading;
    loading = new Promise((resolve,reject) => {
      const script = node('script'); script.src = '/consilium/mermaid.js'; script.async = true;
      let settled = false;
      const timeout = setTimeout(() => fail(),15000);
      function fail() { if (settled) return; settled = true; clearTimeout(timeout); script.remove(); loading = null; reject(new Error('图表组件加载失败，请重试。')); }
      script.addEventListener('error',fail,{once:true});
      script.addEventListener('load',() => {
        if (settled) return;
        clearTimeout(timeout);
        if (!window.mermaid?.render) { fail(); return; }
        try { window.mermaid.initialize({startOnLoad:false,securityLevel:'strict',htmlLabels:false,
          flowchart:{htmlLabels:false},theme:'neutral',fontFamily:'Segoe UI, Microsoft YaHei, sans-serif',
          maxTextSize:maximum,maxEdges:200,suppressErrorRendering:true,
          secure:['secure','securityLevel','startOnLoad','maxTextSize','maxEdges','suppressErrorRendering','htmlLabels','flowchart','theme','themeCSS','themeVariables','fontFamily']});
        } catch { fail(); return; }
        settled = true;
        resolve(window.mermaid);
      },{once:true});
      document.head.append(script);
    });
    return loading;
  }
  function diagram(source) {
    if (cache.has(source)) return cache.get(source);
    const job = queue.catch(() => {}).then(async () => {
      const mermaid = await library(), container = node('div',undefined,'workshop-diagram-measure');
      document.body.append(container);
      try {
        const {svg} = await mermaid.render('sora-diagram-' + ++sequence,source,container);
        if (!svg || svg.length > 512 * 1024) throw new Error('生成的图表过大，请拆分后重试。');
        const document = new DOMParser().parseFromString(svg,'image/svg+xml'), root = document.documentElement;
        const bounds = root.getAttribute('viewBox')?.trim().split(/[\s,]+/).map(Number);
        if (root.localName !== 'svg' || !bounds || bounds.length !== 4 || !bounds.every(Number.isFinite) || bounds[2] <= 0 || bounds[3] <= 0 || Math.max(bounds[2],bounds[3]) > 16384) throw new Error('图表尺寸无效或过大。');
        root.setAttribute('width',String(Math.ceil(bounds[2]))); root.setAttribute('height',String(Math.ceil(bounds[3])));
        return new XMLSerializer().serializeToString(root);
      } finally { container.remove(); }
    });
    queue = job; cache.set(source,job);
    if (cache.size > 24) cache.delete(cache.keys().next().value);
    void job.catch(() => { if (cache.get(source) === job) cache.delete(source); });
    return job;
  }
  window.hakoWorkshopDiagrams = {
    render(source, complete = true) {
      const figure = node('figure',undefined,'workshop-diagram'), status = node('small',complete ? '正在绘制图表…' : '图表生成中，等待代码块完整…');
      status.setAttribute('role','status');
      const image = node('img'); image.alt = 'Mermaid 图表'; image.hidden = true;
      const viewport = node('div',undefined,'workshop-diagram-viewport'); viewport.append(image);
      const actions = node('div',undefined,'workshop-diagram-actions');
      const details = node('details'), pre = node('pre'), code = node('code',source); code.setAttribute('data-language','mermaid');
      pre.append(code); details.append(node('summary','查看图表源码'),pre);
      const retry = node('button','重试渲染','quiet'); retry.type = 'button'; retry.hidden = true;
      const zoom = node('button','原始尺寸','quiet'); zoom.type = 'button'; zoom.hidden = true;
      zoom.addEventListener('click',() => { const expanded = viewport.classList.toggle('is-expanded'); zoom.textContent = expanded ? '适应宽度' : '原始尺寸'; });
      async function draw() {
        retry.hidden = true; status.hidden = false; status.textContent = '正在绘制图表…';
        if (source.length > maximum) { status.textContent = '图表过大，请拆分（最多 20000 字符）。'; details.open = true; return; }
        try {
          const svg = await diagram(source);
          image.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg);
          await image.decode();
          image.hidden = false; status.hidden = true; zoom.hidden = false;
        } catch {
          status.textContent = '图表未能绘制，请检查 Mermaid 语法，或重试渲染。';
          retry.hidden = false; details.open = true;
        }
      }
      retry.addEventListener('click',() => { void draw(); });
      actions.append(zoom,retry); figure.append(status,viewport,actions,details);
      if (complete) void draw();
      return figure;
    }
  };
})();
