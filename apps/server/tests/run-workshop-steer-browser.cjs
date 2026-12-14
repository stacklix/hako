const {chromium} = require('playwright-core');
const assert = require('node:assert/strict');
const {readFileSync,mkdirSync} = require('node:fs');
const path = require('node:path');
const web = path.resolve(__dirname,'../internal/server/web');

(async () => {
  const browser = await chromium.launch({headless:true,...(process.env.CHROME_BIN ? {executablePath:process.env.CHROME_BIN} : {})});
  try {
    const context = await browser.newContext({viewport:{width:1600,height:1000}}), page = await context.newPage();
    page.setDefaultTimeout(10000);
    const origin = 'https://steer.invalid', app = {id:'app',name:'Sora',path:'C:/Code/sora'}, errors = [], compacts = [];
    const states = new Map(['main','side'].map(id => [id,{
      operation:{id:id+'-operation',threadId:id+'-thread',turnId:id+'-turn',state:'running'},
      history:[{id:id+'-initial',kind:'item',role:'user',text:'原始任务'},
        {id:id+'-progress',kind:'item',role:'assistant',text:'补充前的进度',turnId:id+'-turn',startedAtMs:1000}],
      cursor:0, receipt:null, held:null, reads:0, queues:0,usage:{usedTokens:4000,modelContextWindow:16000,updatedAt:Date.now()}
    }]));
    page.on('pageerror',error => errors.push(String(error)));
    await context.addInitScript(() => {
      if (window.top !== window) return;
      localStorage.setItem('hako.workshop.connection.v1',JSON.stringify({id:'PC',name:'Test workstation',address:location.origin+'/agent/',appId:'fixture-app',token:'fixture-token'}));
      localStorage.setItem('hako.workshop.defaults.v1',JSON.stringify({delivery:'steer'}));
      const fetchHTTP = window.fetch.bind(window), streams = new Map();
      window.fixtureEmit = (operation, frame) => {
        const controller = streams.get(operation);
        if (!controller) throw new Error('Fixture stream is not open: '+operation);
        controller.enqueue(new TextEncoder().encode('data: '+JSON.stringify({kind:'event',result:frame})+'\n\n'));
      };
      window.fixtureStreamOpen = operation => streams.has(operation);
      window.fetch = (input,init) => {
        if (new URL(String(input),location.href).pathname !== '/agent/workshop/v1/browser/events') return fetchHTTP(input,init);
        const {operationId} = JSON.parse(init.body);
        return Promise.resolve(new Response(new ReadableStream({start(controller) {
          streams.set(operationId,controller);
          init.signal.addEventListener('abort',() => {
            if (streams.get(operationId) === controller) streams.delete(operationId);
            controller.close();
          },{once:true});
        }}),{headers:{'Content-Type':'text/event-stream'}}));
      };
    });
    await context.route('**/*',async route => {
      const url = new URL(route.request().url()), name = url.pathname.split('/').pop();
      if (url.origin !== origin) return route.abort();
      if (url.pathname.startsWith('/consilium/api/')) return route.fulfill({json:name === 'session'
        ? {username:'owner',csrfToken:'fixture-csrf'} : {[name]:[]}});
      if (url.pathname === '/agent/workshop/v1/browser') {
        const frame = route.request().postDataJSON(), id = (frame.params.threadId || frame.params.operationId || 'main').startsWith('side') ? 'side' : 'main';
        const state = states.get(id); let result = {};
        if (frame.method === 'connection.open') result = {protocol:'hako.workshop/1',computerId:'PC'};
        if (frame.method === 'applications.list') result = {applications:[app],sessions:[{id:'main-thread',operationId:states.get('main').operation.id,title:'Steer 顺序验收',applicationId:'app',cwd:app.path,state:states.get('main').operation.state,lastSentAt:Math.floor(Date.now()/1000)}],nextCursor:null};
        if (frame.method === 'models.list') result = {models:[
          {id:'gpt-5',name:'GPT-5',isDefault:true,serviceTiers:[{id:'priority',name:'Fast'}]},
          {id:'live-model',name:'Live',serviceTiers:[{id:'priority',name:'Fast'}]}
        ]};
        if (frame.method === 'commands.list') result = {tasks:[]};
        if (frame.method === 'sidechat.list') result = {sessions:[{id:'side-thread',parentThreadId:'main-thread',title:'独立侧聊',state:'running',operationId:'side-operation'}],nextCursor:null};
        if (frame.method === 'history.read') { state.reads++; result = {entries:state.history,artifacts:[],nextCursor:null,operationId:state.operation.id,model:'gpt-5',reasoningEffort:'xhigh',contextUsage:state.usage}; }
        if (frame.method === 'operation.read') result = {cursor:frame.params.cursor,events:[],operation:state.operation,approvals:[],artifacts:[],followups:[]};
        if (frame.method === 'message.queue') { state.queues++; state.receipt = frame.params.requestId; result = {id:state.receipt,revision:0,state:'queued'}; }
        if (frame.method === 'message.steer') { state.held = route; return; }
        if (frame.method === 'thread.compact') {
          compacts.push(frame.params);
          state.operation = {...state.operation,id:frame.params.requestId,state:'starting'};
          state.usage = {usedTokens:null,modelContextWindow:null,updatedAt:Date.now()+1000};
          result = {...state.operation,contextUsage:state.usage};
        }
        return route.fulfill({json:{kind:'result',id:frame.id,result}});
      }
      const file = !name.includes('.') ? 'index.html' : name;
      if (!/^(?:index\.html|[a-z-]+\.(?:js|css|svg))$/.test(file)) return route.abort();
      return route.fulfill({contentType:file.endsWith('.js') ? 'text/javascript' : file.endsWith('.css') ? 'text/css' : file.endsWith('.svg') ? 'image/svg+xml' : 'text/html',body:readFileSync(path.join(web,file))});
    });
    await page.goto(origin+'/consilium/workshop');
    await page.waitForFunction(() => window.hakoWorkshop && document.body.classList.contains('is-authenticated'));
    await page.evaluate(() => window.hakoWorkshop.start());
    await page.locator('#workshop-tab-all').click();
    try { await page.locator('.workshop-session').filter({hasText:'Steer 顺序验收'}).click(); }
    catch (error) { console.error({errors,status:await page.locator('#workshop-catalog-status').innerText(),detail:await page.locator('#workshop-error').innerText(),projects:await page.locator('#workshop-projects').innerText()}); throw error; }
    const project = page.locator('#workshop-projects .workshop-project').first();
    await project.locator('summary').click();
    await page.waitForFunction(() => !document.querySelector('#workshop-projects details').open);
    await page.locator('#workshop-tab-active').click();
    assert.equal(await project.evaluate(element => element.open),true);
    await page.locator('#workshop-tab-all').click();
    assert.equal(await project.evaluate(element => element.open),false);
    await project.locator('summary').click();
    const model = page.locator('#workshop-current-model');
    await model.filter({hasText:'GPT-5 · Standard · Extra High'}).waitFor();
    await page.locator('#workshop-more-toggle').click();
    await page.locator('#workshop-settings-open').click();
    await page.locator('#workshop-tier').selectOption('priority');
    await page.locator('#workshop-settings-close').click();
    assert.equal(await model.innerText(), 'GPT-5 · Fast · Extra High');
    const modelBox = await model.boundingBox(), ring = await page.locator('#workshop-context-toggle').boundingBox();
    const workspace = await page.locator('#workshop-worktree-open').boundingBox();
    assert.ok(modelBox.x + modelBox.width <= ring.x && ring.x + ring.width <= workspace.x);
    assert.ok(Math.abs(modelBox.y + modelBox.height/2 - ring.y - ring.height/2) < 2);
    await page.locator('#workshop-context-toggle').click();
    await page.locator('#workshop-context-tip').waitFor();
    assert.match(await page.locator('#workshop-context-used').innerText(),/4k \/ 16k tokens · 25%/);
    assert.equal(await page.locator('#workshop-context-toggle').getAttribute('aria-label'),'上下文剩余 75%');
    await page.keyboard.press('Escape');
    assert.equal(await page.locator('#workshop-context').evaluate(element => element.open),false);
    for (const id of ['main','side']) {
      const side = id === 'side', state = states.get(id), prefix = side ? '#workshop-sidechat' : '#workshop';
      if (side) await page.locator('#workshop-sidechat-toggle').click();
      const rows = () => page.locator(prefix+'-transcript .workshop-message-text, '+prefix+'-transcript .workshop-markdown').allTextContents();
      const expected = ['原始任务','补充前的进度','中途补充','补充后的回复'];
      const check = async value => assert.deepEqual((await rows()).map(text => text.trim()),value,id);
      const emit = async events => {
        await page.waitForFunction(operation => window.fixtureStreamOpen(operation),state.operation.id);
        await page.evaluate(([operation,frame]) => window.fixtureEmit(operation,frame),[state.operation.id,{
          cursor:++state.cursor,events,operation:state.operation,approvals:[],artifacts:[],followups:[],hasMore:false
        }]);
      };
      const refresh = async () => {
        const before = state.reads;
        await page.locator(side ? '#workshop-sidechat-refresh' : '#workshop-refresh').click();
        await new Promise((resolve,reject) => {
          const until = Date.now()+10000, poll = () => state.reads > before ? resolve() : Date.now() > until ? reject(new Error('History was not read')) : setTimeout(poll,20); poll();
        });
        await page.waitForFunction(selector => !document.querySelector(selector).disabled,prefix+'-send');
        await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
      };
      await page.waitForFunction(selector => !document.querySelector(selector).disabled,prefix+'-send');
      await page.locator(prefix+'-message').fill('中途补充'); await page.locator(prefix+'-message').press('Enter');
      await page.waitForFunction(selector => !!document.querySelector(selector+' .workshop-message-delivery'),prefix+'-transcript');
      const reply = {id:id+'-reply',kind:'item',role:'assistant',text:'补充后的回复',turnId:state.operation.turnId,startedAtMs:3000};
      state.operation.model = side ? 'side-model' : 'live-model';
      state.operation.reasoningEffort = side ? 'low' : 'high';
      await emit([reply]);
      await page.locator(prefix+'-transcript .workshop-message.assistant').filter({hasText:'补充后的回复'}).waitFor(); await check(expected);
      assert.equal(await model.innerText(), 'Live · Fast · High');
      const deadline = Date.now()+10000;
      while (!state.held && Date.now() < deadline) await new Promise(resolve => setTimeout(resolve,10));
      assert.ok(state.held,'A steer request must be submitted');
      await state.held.fulfill({json:{kind:'result',id:state.held.request().postDataJSON().id,result:{state:'steered'}}});
      await page.waitForFunction(selector => !document.querySelector(selector+' .workshop-message-delivery'),prefix+'-transcript');
      state.history = [reply]; await refresh(); await check(expected);
      const canonical = {id:state.receipt,kind:'item',role:'user',text:'中途补充',turnId:state.operation.turnId,startedAtMs:2000};
      state.history = [reply,canonical]; await refresh(); await check(expected);
      await emit([{id:state.receipt,kind:'followup',role:'user',text:'中途补充',state:'queued'}, {...reply,text:'补充后的回复继续'}]);
      await page.locator(prefix+'-transcript .workshop-message.assistant').filter({hasText:'补充后的回复继续'}).waitFor();
      await check([...expected.slice(0,-1),'补充后的回复继续']);
      assert.doesNotMatch(await page.locator(prefix+'-transcript .workshop-message.user').filter({hasText:'中途补充'}).innerText(),/排队中|已追加/);
      assert.equal(state.queues,1);
    }
    await page.locator('#workshop-sidechat-toggle').click();
    const main = states.get('main'); main.operation.state='completed';
    await page.evaluate(frame => window.fixtureEmit(frame.operation.id,frame),{
      cursor:++main.cursor,events:[],operation:main.operation,approvals:[],artifacts:[],followups:[],hasMore:false
    });
    await page.locator('#workshop-more-toggle').click();
    await page.waitForFunction(() => !document.getElementById('workshop-compact').disabled);
    await page.locator('#workshop-message').fill('压缩后继续编辑的草稿');
    await page.locator('#workshop-compact').click();
    await page.waitForFunction(() => document.getElementById('workshop-state').textContent === '正在启动');
    assert.equal(compacts.length,1); assert.equal(compacts[0].threadId,'main-thread');
    assert.equal(await page.locator('#workshop-message').inputValue(),'压缩后继续编辑的草稿');
    assert.equal(await page.locator('#workshop-context-toggle').getAttribute('aria-label'),'上下文暂无统计');
    main.operation.state='completed'; main.usage={usedTokens:1600,modelContextWindow:16000,updatedAt:Date.now()+2000};
    await page.waitForFunction(operation => window.fixtureStreamOpen(operation),main.operation.id);
    await page.evaluate(frame => window.fixtureEmit(frame.operation.id,frame),{
      cursor:1,events:[{id:'compact-completed',kind:'notice',text:'上下文压缩已完成。'}],
      operation:{...main.operation,contextUsage:main.usage},approvals:[],artifacts:[],followups:[],hasMore:false
    });
    await page.locator('#workshop-context-toggle').click();
    await page.waitForFunction(() => document.getElementById('workshop-context-used').textContent.includes('1.6k / 16k'));
    await model.filter({hasText:'GPT-5 · Fast · Extra High'}).waitFor();
    assert.equal(await page.locator('#workshop-context-toggle').getAttribute('aria-label'),'上下文剩余 90%');
    const tip = await page.locator('#workshop-context-tip').boundingBox(), editor = await page.locator('#workshop-editor').boundingBox();
    assert.ok(tip.x >= editor.x && tip.x+tip.width <= editor.x+editor.width,'Context details remain inside the conversation');
    assert.equal(await page.locator('#workshop-message').inputValue(),'压缩后继续编辑的草稿');
    if (process.env.SCREENSHOT_DIR) {
      mkdirSync(process.env.SCREENSHOT_DIR,{recursive:true});
      await page.screenshot({path:path.join(process.env.SCREENSHOT_DIR,process.env.SCREENSHOT_NAME)});
    }
    assert.deepEqual(errors,[]);
    console.log('PASS: main and sidechat steer ordering, independent tab folding, context ring and details, direct compaction and draft preservation');
  } finally { await browser.close(); }
})().catch(error => {console.error(error);process.exitCode=1;});
