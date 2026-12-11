const {chromium} = require('playwright-core');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const path = require('node:path');
const web = path.resolve(__dirname, '../internal/server/web');
const markup = readFileSync(path.join(web, 'index.html'), 'utf8').match(/<button id="terminal-resume"[^]*?<\/button>/)[0];
(async () => {
  const browser = await chromium.launch({headless:true, ...(process.env.CHROME_BIN ? {executablePath:process.env.CHROME_BIN} : {})});
  try {
    const context = await browser.newContext({viewport:{width:1280,height:800}});
    await context.route('https://dock.invalid/**', route => {
      const name = new URL(route.request().url()).pathname.slice(1);
      if (['terminal.css','session-dock.js'].includes(name)) return route.fulfill({contentType:name.endsWith('.js')?'text/javascript':'text/css',body:readFileSync(path.join(web,name))});
      return route.fulfill({contentType:'text/html',body:`<!doctype html><meta charset="utf-8"><style>[hidden]{display:none!important}body{margin:0}#send{position:fixed;right:24px;bottom:24px}</style><link rel="stylesheet" href="/terminal.css">${markup}<button id="send">发送 ↑</button><script src="/session-dock.js" defer></script>`});
    });
    const page = await context.newPage(), errors = [];
    page.setDefaultTimeout(10000);
    page.on('pageerror', error => errors.push(String(error)));
    await page.goto('https://dock.invalid/');
    await page.evaluate(() => {
      const dock = document.getElementById('terminal-resume');
      document.getElementById('terminal-global-count').textContent = '2 个活动会话';
      dock.hidden = false;
      window.opens = 0;
      dock.addEventListener('click', () => window.opens++);
    });
    const dock = page.locator('#terminal-resume');
    const folded = async () => {
      await page.waitForFunction(() => {
        const rect = document.getElementById('terminal-resume').getBoundingClientRect();
        return Math.abs(Math.min(innerWidth,rect.right) - Math.max(0,rect.left) - 28) < 1;
      });
    };
    await folded();
    let rect = await dock.boundingBox();
    assert.ok(rect.y < 500, 'Initial dock is away from the bottom composer');
    assert.equal(await page.locator('#send').evaluate(button => document.elementFromPoint(button.getBoundingClientRect().x+5,button.getBoundingClientRect().y+5)===button),true);
    await page.mouse.move(1270,rect.y+20);
    await page.waitForFunction(() => document.getElementById('terminal-resume').getBoundingClientRect().right <= innerWidth + 1);
    assert.match(await dock.innerText(),/2 个活动会话/);
    await dock.click();assert.equal(await page.evaluate(()=>window.opens),1);
    // Drag the expanded button across the viewport, then release near the left edge.
    rect = await dock.boundingBox();
    await page.mouse.move(rect.x+50,rect.y+20);await page.mouse.down();
    await page.mouse.move(70,180,{steps:12});await page.mouse.up();
    assert.equal(await dock.getAttribute('data-side'),'left');
    assert.equal(await page.evaluate(()=>window.opens),1,'Dragging must not navigate');
    await page.mouse.move(600,400);await folded();
    const stored = await page.evaluate(()=>JSON.parse(localStorage.getItem('hako.session-dock.v1'))['terminal-resume']);
    assert.equal(stored.side,'left');
    assert.ok(stored.fraction > 0 && stored.fraction < .5);
    await page.reload();await page.evaluate(()=>document.getElementById('terminal-resume').hidden=false);await folded();
    assert.equal(await dock.getAttribute('data-side'),'left');
    assert.ok(Math.abs((await dock.boundingBox()).y-stored.fraction*(800-44)) < 3);
    // Keyboard users can expand and activate a collapsed handle.
    await dock.focus();
    await page.waitForFunction(()=>document.getElementById('terminal-resume').getBoundingClientRect().left>=-1);
    await page.evaluate(()=>{window.opens=0;document.getElementById('terminal-resume').addEventListener('click',()=>window.opens++);});
    await page.keyboard.press('Enter');assert.equal(await page.evaluate(()=>window.opens),1);
    await dock.evaluate(button=>button.blur());
    await page.setViewportSize({width:1000,height:400});await folded();
    rect=await dock.boundingBox();assert.ok(rect.y>=0&&rect.y+rect.height<=400);
    // Two separately registered session handles cannot land on top of each other.
    await context.addInitScript(() => {
      localStorage.setItem('hako.session-dock.v1',JSON.stringify({'terminal-resume':{side:'right',fraction:.4},second:{side:'right',fraction:.4}}));
    });
    // Add the second marker before the deferred production script executes.
    await context.route('https://dock.invalid/two',route=>route.fulfill({contentType:'text/html',body:`<!doctype html><meta charset="utf-8"><style>[hidden]{display:none!important}</style><link rel="stylesheet" href="/terminal.css">${markup.replace(' hidden','')}${markup.replace('terminal-resume"','second"').replace(' hidden','')}<script src="/session-dock.js" defer></script>`}));
    await page.goto('https://dock.invalid/two');
    await page.mouse.move(500,200);await folded();
    const positions = await page.locator('[data-session-dock]').evaluateAll(buttons=>buttons.filter(button=>!button.hidden).map(button=>({top:button.getBoundingClientRect().top,bottom:button.getBoundingClientRect().bottom})));
    assert.ok(positions[1].top>=positions[0].bottom+11||positions[0].top>=positions[1].bottom+11);
    assert.deepEqual(errors,[]);
    console.log('PASS: edge collapse, hover expansion, send button access, drag without navigation, saved position, keyboard activation, resize and multiple handles');
  } finally { await browser.close(); }
})().catch(error => {console.error(error);process.exitCode=1;});
