const {chromium}=require('playwright-core');
const assert=require('node:assert/strict');
const {readFileSync,mkdirSync}=require('node:fs');
const path=require('node:path'),{randomUUID}=require('node:crypto');
const web=path.resolve(__dirname,'../internal/server/web');
(async()=>{
  const browser=await chromium.launch({headless:true,...(process.env.CHROME_BIN?{executablePath:process.env.CHROME_BIN}:{})});
  try{
    const context=await browser.newContext({viewport:{width:1536,height:1100}}),page=await context.newPage();
    const origin='https://'+randomUUID()+'.invalid',errors=[],external=[];
    const app={id:'app',name:'Sora Web',path:'C:/Code/sora'},now=Math.floor(Date.now()/1000);
    const artifacts=['mobile','desktop','unknown'].map((name,i)=>({id:String(i+1).repeat(24),name,path:`C:/Code/sora/${name}.html`,threadId:'thread-1'}));
    const html={mobile:'<!doctype html><meta name="hako-prototype-device" content="mobile"><meta name="viewport" content="width=device-width,initial-scale=1"><style>body{margin:0;background:#f5f7f3;font:16px system-ui;color:#203d30}header{padding:44px 24px 20px;background:#fff}h1{font-size:26px}main{padding:24px}.card{background:#fff;border-radius:18px;padding:22px;margin-bottom:16px}strong{font-size:32px}small{color:#809387}</style><header><small>DECEMBER 2026</small><h1>今日概览</h1><p>把重要的事放在眼前。</p></header><main><div class="card"><small>本周完成</small><p><strong>12</strong> 项任务</p></div><div class="card"><h2>接下来</h2><p>继续完善 Sora Web 原型预览</p></div></main><script>document.body.dataset.ran="yes"</script>',
      desktop:'<!doctype html><meta name="hako-prototype-device" content="desktop"><h1>Desktop dashboard</h1><script>document.body.dataset.ran="yes"</script>',
      unknown:'<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><h1>Unclassified responsive page</h1>'};
    const history=[{id:'turn',kind:'turn',turnId:'turn-1',turn:{id:'turn-1',state:'completed'}},{id:'plan',kind:'plan',turnId:'turn-1',plan:[{step:'实现原型预览页签',status:'completed'},{step:'验证手机与桌面分流',status:'inProgress'}]},
      ...artifacts.map(item=>({id:'reply-'+item.name,kind:'item',role:'assistant',turnId:'turn-1',text:'visualize'+JSON.stringify({path:item.path,title:item.name})+''}))];
    page.on('pageerror',error=>{errors.push(String(error));console.error(String(error));});
    page.on('dialog',async dialog=>{errors.push('Native dialog '+dialog.type());await dialog.dismiss();});
    await context.addInitScript(()=>{
      if(window.top!==window)return;
      localStorage.setItem('hako.workshop.connection.v1',JSON.stringify({id:'PC',name:'Test workstation',address:location.origin+'/agent/',appId:'fixture-app',token:'fixture-token'}));
      window.EventSource=class{close(){}};
    });
    await context.route('**/*',async route=>{
      const request=route.request(),url=new URL(request.url()),name=url.pathname.split('/').pop();
      if(url.origin!==origin){external.push(url.href);return route.abort();}
      if(url.pathname.startsWith('/consilium/api/'))return route.fulfill({json:name==='session'?{username:'owner',csrfToken:'fixture-csrf'}:name==='agents'?{agents:[]}:name==='applications'?{applications:[]}:name==='databases'?{databases:[]}: {}});
      if(url.pathname.startsWith('/agent/workshop/v1/artifacts/')){const artifact=artifacts.find(item=>item.id===name);return route.fulfill({contentType:'text/html',body:html[artifact.name]});}
      if(url.pathname==='/agent/workshop/v1/browser'){
        const frame=request.postDataJSON();let result={};
        if(frame.method==='connection.open')result={protocol:'hako.workshop/1',computerId:'PC'};
        if(frame.method==='applications.list')result={applications:[app],sessions:['thread-1','thread-2'].map(id=>({id,title:id==='thread-1'?'原型预览开发':'另一个会话',applicationId:'app',cwd:app.path,state:'completed',lastSentAt:now})),nextCursor:null};
        if(frame.method==='models.list')result={models:[]};
        if(frame.method==='commands.list')result={tasks:[]};
        if(frame.method==='history.read')result={entries:frame.params.threadId==='thread-1'?history:[{id:'other',kind:'item',role:'assistant',text:'另一个会话没有预览'}],artifacts:frame.params.threadId==='thread-1'?artifacts:[],nextCursor:null};
        return route.fulfill({json:{kind:'result',id:frame.id,result}});
      }
      const file=!name.includes('.')?'index.html':name;
      if(!/^(?:index\.html|[a-z-]+\.(?:js|css|svg))$/.test(file))return route.abort();
      return route.fulfill({contentType:file.endsWith('.js')?'text/javascript':file.endsWith('.css')?'text/css':file.endsWith('.svg')?'image/svg+xml':'text/html',headers:{'Content-Security-Policy':`default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self' https:; img-src 'self' blob: data:; frame-src 'self' blob:; worker-src 'self'; base-uri 'none'; form-action 'self'`},body:readFileSync(path.join(web,file))});
    });
    await page.goto(origin+'/consilium/workshop');
    await page.waitForFunction(()=>window.hakoWorkshop&&document.body.classList.contains('is-authenticated'));
    await page.evaluate(()=>window.hakoWorkshop.start());
    await page.locator('#workshop-tab-all').click();
    await page.locator('.workshop-session').filter({hasText:'原型预览开发'}).click();
    await page.locator('.workshop-artifact-card').first().waitFor();
    await page.locator('#workshop-prototype-toggle').click();
    assert.match(await page.locator('#workshop-prototype-status').innerText(),/点击会话中的原型/);
    await page.getByRole('button',{name:'预览原型：mobile',exact:true}).click();
    const phone=page.frameLocator('#workshop-prototype-frame');
    await phone.getByRole('heading',{name:'今日概览'}).waitFor();
    assert.equal(await phone.locator('html').evaluate(()=>innerWidth),390);
    assert.equal(await phone.locator('html').evaluate(()=>innerHeight),844);
    assert.equal(await page.locator('#workshop-prototype-device option:checked').innerText(),'iPhone 14');
    assert.equal(await page.locator('#workshop-prototype-status').innerText(),'iPhone 14 · 390 × 844');
    assert.equal(await page.locator('#workshop-prototype-phone').evaluate(element=>getComputedStyle(element,'::after').pointerEvents),'none');
    assert.equal(await page.locator('.workshop-prototype-home-indicator').evaluate(element=>getComputedStyle(element).pointerEvents),'none');
    assert.equal(await phone.locator('html').evaluate(()=>document.compatMode),'CSS1Compat');
    assert.equal(await phone.locator('body').getAttribute('data-ran'),null);
    const token=await phone.locator('body').evaluate(()=>window.previewInstance=crypto.randomUUID());
    await page.locator('#workshop-plan-toggle').click();assert.equal(await page.locator('#workshop-plan-body').isVisible(),true);
    await page.locator('#workshop-prototype-toggle').click();
    assert.equal(await phone.locator('body').evaluate(()=>window.previewInstance),token,'Switching workspace tabs preserves the same phone document');
    if(process.env.SCREENSHOT_DIR){mkdirSync(process.env.SCREENSHOT_DIR,{recursive:true});await page.screenshot({path:path.join(process.env.SCREENSHOT_DIR,process.env.SCREENSHOT_NAME)});}
    const popupPromise=context.waitForEvent('page');
    await page.getByRole('button',{name:'预览原型：desktop',exact:true}).click();
    const desktop=await popupPromise;await desktop.waitForLoadState('domcontentloaded');
    await desktop.frameLocator('iframe').getByRole('heading',{name:'Desktop dashboard'}).waitFor();
    assert.ok(await desktop.frameLocator('iframe').locator('html').evaluate(()=>innerWidth)>=1000);
    assert.equal(await desktop.frameLocator('iframe').locator('body').getAttribute('data-ran'),null);
    assert.equal(await desktop.locator('iframe').getAttribute('sandbox'),'');
    assert.equal(await page.locator('#workshop-prototype-stage').isVisible(),false);
    assert.equal(await page.locator('#workshop-prototype-desktop-link').isVisible(),true);
    await page.getByRole('button',{name:'预览原型：unknown',exact:true}).click();
    await page.locator('#workshop-prototype-type-mobile').click();
    await phone.getByRole('heading',{name:'Unclassified responsive page'}).waitFor();
    const count=context.pages().length;
    await page.locator('.workshop-session').filter({hasText:'另一个会话'}).click();
    await page.getByText('另一个会话没有预览',{exact:true}).waitFor();
    assert.equal(await page.locator('#workshop-prototype-stage').isVisible(),false);
    await page.locator('.workshop-session').filter({hasText:'原型预览开发'}).click();
    await phone.getByRole('heading',{name:'Unclassified responsive page'}).waitFor();
    assert.equal(context.pages().length,count,'Switching conversations does not open another desktop tab');
    await page.locator('#workshop-prototype-toggle').click();
    assert.equal(await page.locator('#workshop-editor').getAttribute('data-plan-expanded'),'false');
    await page.locator('#workshop-prototype-toggle').click();
    assert.deepEqual(external,[]);assert.deepEqual(errors,[]);
    console.log('PASS: real 390px phone iframe, plan/preview tabs, desktop browser tab, sandbox isolation, unknown-device choice, per-conversation preview and collapse/expand');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
