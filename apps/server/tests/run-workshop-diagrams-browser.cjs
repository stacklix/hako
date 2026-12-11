const {chromium}=require('playwright-core');
const assert=require('node:assert/strict');
const {readFileSync,mkdirSync}=require('node:fs');
const path=require('node:path');
const web=path.resolve(__dirname,'../internal/server/web');
(async()=>{
  const browser=await chromium.launch({headless:true,...(process.env.CHROME_BIN?{executablePath:process.env.CHROME_BIN}:{})});
  try{
    const context=await browser.newContext({viewport:{width:1536,height:1100}}),page=await context.newPage(),origin='https://diagrams.invalid',errors=[],external=[];
    page.setDefaultTimeout(20000);
    const flow='flowchart LR\n A[输入任务] --> B{计划模式?}\n B -->|是| C[讨论并确认方案]\n B -->|否| D[执行任务]\n C --> D\n D --> E[返回结果]';
    const sequence='sequenceDiagram\n participant U as 用户\n participant W as 网页工坊\n U->>W: 发送任务\n W-->>U: 立即显示消息\n W-->>U: 返回执行结果';
    const history=[{id:'flow',kind:'item',role:'assistant',text:'### 任务流程\n\n```mermaid\n'+flow+'\n```'},
      {id:'sequence',kind:'item',role:'assistant',text:'### 消息交互\n\n```mermaid\n'+sequence+'\n```'}];
    page.on('pageerror',error=>errors.push(String(error)));
    await context.addInitScript(()=>{if(window.top!==window)return;localStorage.setItem('hako.workshop.connection.v1',JSON.stringify({id:'PC',name:'Test workstation',address:location.origin+'/agent/',appId:'fixture-app',token:'fixture-token'}));});
    await context.route('**/*',async route=>{
      const url=new URL(route.request().url()),name=url.pathname.split('/').pop();
      if(url.origin!==origin){external.push(url.href);return route.abort();}
      if(url.pathname.startsWith('/consilium/api/'))return route.fulfill({json:name==='session'?{username:'owner',csrfToken:'fixture-csrf'}:name==='agents'?{agents:[]}:name==='applications'?{applications:[]}:name==='databases'?{databases:[]}: {}});
      if(url.pathname==='/agent/workshop/v1/browser'){
        const frame=route.request().postDataJSON();let result={};
        if(frame.method==='connection.open')result={protocol:'hako.workshop/1',computerId:'PC'};
        if(frame.method==='applications.list')result={applications:[{id:'app',name:'Sora',path:'C:/Code/sora'}],sessions:[{id:'thread',title:'流程图渲染验收',applicationId:'app',cwd:'C:/Code/sora',state:'completed',lastSentAt:Math.floor(Date.now()/1000)}],nextCursor:null};
        if(frame.method==='history.read')result={entries:history,artifacts:[],nextCursor:null};
        if(frame.method==='models.list')result={models:[]};
        if(frame.method==='commands.list')result={tasks:[]};
        if(frame.method==='sidechat.list')result={sessions:[],nextCursor:null};
        return route.fulfill({json:{kind:'result',id:frame.id,result}});
      }
      const file=!name.includes('.')?'index.html':name;
      if(!/^(?:index\.html|[a-z-]+\.(?:js|css|svg))$/.test(file))return route.abort();
      return route.fulfill({contentType:file.endsWith('.js')?'text/javascript':file.endsWith('.css')?'text/css':file.endsWith('.svg')?'image/svg+xml':'text/html',
        headers:{'Content-Security-Policy':"default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; connect-src 'self' https:; frame-src 'self' blob:; worker-src 'self'; base-uri 'none'; form-action 'self'"},body:readFileSync(path.join(web,file))});
    });
    await page.goto(origin+'/consilium/workshop');
    await page.waitForFunction(()=>window.hakoWorkshop&&document.body.classList.contains('is-authenticated'));
    await page.evaluate(()=>window.hakoWorkshop.start());await page.locator('#workshop-tab-all').click();
    await page.locator('.workshop-session').filter({hasText:'流程图渲染验收'}).click();
    await page.waitForFunction(()=>document.querySelectorAll('.workshop-diagram img').length===2&&[...document.querySelectorAll('.workshop-diagram img')].every(image=>image.complete&&image.naturalWidth>0&&!image.hidden));
    assert.equal(await page.locator('.workshop-diagram').count(),2);
    const first=page.locator('.workshop-diagram').first();
    assert.match(decodeURIComponent(await first.locator('img').getAttribute('src')),/输入任务/);
    assert.equal(await first.locator('svg').count(),0,'Generated SVG is displayed as an image, never inserted into the conversation DOM');
    await first.getByRole('button',{name:'原始尺寸'}).click();
    assert.equal(await first.locator('.workshop-diagram-viewport').evaluate(element=>element.classList.contains('is-expanded')),true);
    await first.getByRole('button',{name:'适应宽度'}).click();
    await page.locator('#workshop-transcript').evaluate(element=>element.scrollTop=0);
    if(process.env.SCREENSHOT_DIR){mkdirSync(process.env.SCREENSHOT_DIR,{recursive:true});await page.screenshot({path:path.join(process.env.SCREENSHOT_DIR,process.env.SCREENSHOT_NAME)});}
    await page.evaluate(()=>{
      window.diagramCalls=0;window.diagramActive=0;window.diagramMaxActive=0;
      const render=window.mermaid.render.bind(window.mermaid);
      window.mermaid.render=async(...args)=>{window.diagramCalls++;window.diagramActive++;window.diagramMaxActive=Math.max(window.diagramMaxActive,window.diagramActive);try{return await render(...args);}finally{window.diagramActive--;}};
      window.testDiagram=source=>{const element=window.hakoWorkshopMarkdown.render(source);document.getElementById('workshop-transcript').append(element);return element;};
    });
    await page.evaluate(flow=>window.testDiagram('```flowchart\n'+flow+'\n```'),flow);
    await page.waitForFunction(()=>document.querySelectorAll('.workshop-diagram img:not([hidden])').length===3);
    assert.equal(await page.evaluate(()=>window.diagramCalls),0,'Identical source reuses its SVG across messages');
    await page.evaluate(()=>window.testDiagram('```mermaid\nflowchart TD\n A -->'));
    assert.match(await page.locator('.workshop-diagram').last().innerText(),/等待代码块完整/);
    assert.equal(await page.evaluate(()=>window.diagramCalls),0);
    await page.evaluate(()=>window.testDiagram('```mermaid\nnot-a-real-diagram !!!\n```'));
    const invalid=page.locator('.workshop-diagram').last();
    await invalid.getByRole('button',{name:'重试渲染'}).waitFor();
    assert.equal(await invalid.locator('details').evaluate(element=>element.open),true);
    await page.evaluate(()=>window.testDiagram('```mermaid\nflowchart TD\n X[队列恢复] --> Y[正常绘制]\n```'));
    await page.locator('.workshop-diagram').last().locator('img:not([hidden])').waitFor();
    await page.evaluate(()=>window.testDiagram('```mermaid\n%%{init: {"securityLevel":"loose","htmlLabels":true,"flowchart":{"htmlLabels":true}}}%%\nflowchart LR\n A["<img src=\'https://leak.invalid/pixel\' onerror=\'window.pwned=true\'>"] --> B[Safe]\n click B "javascript:window.pwned=true"\n```'));
    await page.waitForFunction(()=>{const item=[...document.querySelectorAll('.workshop-diagram')].at(-1);return !item.querySelector('img').hidden||!item.querySelector('button:nth-of-type(2)')?.hidden&&item.querySelector('details').open;});
    assert.equal(await page.evaluate(()=>window.pwned),undefined);
    assert.equal(await page.locator('.workshop-diagram-measure').count(),0);
    assert.equal(await page.evaluate(()=>window.diagramMaxActive),1);
    assert.deepEqual(external,[]);assert.deepEqual(errors,[]);
    console.log('PASS: Chinese flowcharts, sequence diagrams, local SVG image rendering, source/zoom, cache, streaming fences, error recovery, serialized drawing and inert untrusted diagram content');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
