// Document-start adapter for the isolated HTML note reader.
(() => {
  const appearance = matchMedia('(prefers-color-scheme: dark)');

  if (window.echarts) {
    const init = echarts.init;
    const resize = new ResizeObserver(entries => {
      for (const { target, contentRect } of entries) {
        const chart = echarts.getInstanceByDom(target);
        if (!chart) resize.unobserve(target);
        else if (contentRect.width && contentRect.height &&
                 (chart.getWidth() !== contentRect.width || chart.getHeight() !== contentRect.height)) {
          chart.resize();
        }
      }
    });
    echarts.init = (element, theme, options) => {
      const chart = init(element, theme ?? (appearance.matches ? 'dark' : null), options);
      if (element instanceof HTMLElement) {
        element.style.maxWidth = '100%';
        if (theme == null) element.dataset.notebookTheme = 'auto';
        else delete element.dataset.notebookTheme;
        resize.observe(element);
      }
      return chart;
    };
    appearance.addEventListener('change', () => {
      for (const el of document.querySelectorAll('[data-notebook-theme="auto"]')) {
        const chart = echarts.getInstanceByDom(el);
        if (!chart) continue;
        // setTheme rebuilds the initial model. Keep live data and user selections, not old theme defaults.
        const current = chart.getOption();
        if (!current) continue;
        const state = {};
        for (const [key, fields] of Object.entries({
          series: ['data', 'selectedMap'], dataset: ['source'], xAxis: ['data'], yAxis: ['data'],
          legend: ['selected'], dataZoom: ['start', 'end']
        })) {
          if (!current[key]?.length) continue;
          state[key] = current[key].map(item =>
            Object.fromEntries(fields.filter(field => item?.[field] != null).map(field => [field, item[field]]))
          );
        }
        chart.setTheme(appearance.matches ? 'dark' : {}, { silent: true });
        chart.setOption(state, { silent: true });
      }
    });
  }

  if (!window.mermaid) return;
  const diagrams = new WeakMap();
  let sequence = 0;
  function configure() {
    mermaid.initialize({
      startOnLoad: false, securityLevel: 'strict', suppressErrorRendering: true,
      theme: appearance.matches ? 'dark' : 'default', flowchart: { htmlLabels: false }
    });
  }
  async function draw(node) {
    // A note may also manage its own diagrams through mermaid.run().
    if (!diagrams.has(node) && node.hasAttribute('data-processed')) return;
    const source = diagrams.get(node)?.source ?? node.textContent.trim();
    const id = 'notebookDiagram' + ++sequence;
    diagrams.set(node, { source, id });
    node.dataset.processed = 'true';
    try {
      const { svg, bindFunctions } = await mermaid.render(id, source);
      if (diagrams.get(node).id !== id) return;
      node.innerHTML = svg;
      bindFunctions?.(node);
    } catch {
      if (diagrams.get(node).id !== id) return;
      node.removeAttribute('data-processed');
      node.textContent = '图表无法渲染，请让 AI 检查 Mermaid 语法。\n' + source;
    }
  }
  const render = () => document.querySelectorAll('.mermaid').forEach(draw);
  configure();
  document.addEventListener('DOMContentLoaded', render, { once: true });
  appearance.addEventListener('change', () => { configure(); render(); });
})();
