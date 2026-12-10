const {chromium}=require('playwright-core');
const assert=require('node:assert/strict');
const {readFileSync,mkdirSync}=require('node:fs');
const path=require('node:path'),{randomUUID}=require('node:crypto');
const web=path.resolve(__dirname,'../internal/server/web');
(async()=>{
  const browser=await chromium.launch({headless:true,...(process.env.CHROME_BIN?{executablePath:process.env.CHROME_BIN}:{})});
  try{
    const context=await browser.newContext({viewport:{width:1440,height:1000}}),page=await context.newPage();
    const errors=[],calls=[],backups=new Map(),origin='https://'+randomUUID()+'.invalid';
    let sockets=0;
    page.on('pageerror',error=>errors.push(String(error)));
    page.on('console',message=>{if(message.type()==='error'&&!message.text().includes('404'))errors.push(message.text());});
    page.on('dialog',async dialog=>{errors.push('Native dialog '+dialog.type());await dialog.dismiss();});
    await page.exposeFunction('countSocket',()=>sockets++);
    await page.addInitScript(()=>{window.EventSource=class{close(){}};window.WebSocket=class{constructor(){window.countSocket();}};});
    await context.route('**/*',async route=>{
      const request=route.request(),url=new URL(request.url()),name=url.pathname.split('/').pop();
      if(url.pathname.startsWith('/consilium/api/')){
        if(url.pathname.includes('/connection-backups/')){
          const key=url.pathname.split('/connection-backups/')[1];calls.push({key,method:request.method(),body:request.postData()});
          if(request.method()==='PUT'){
            assert.equal(request.headers()['x-csrf-token'],'fixture-csrf');
            const record={envelope:request.postDataJSON(),createdAt:new Date().toISOString(),updatedAt:new Date().toISOString()};backups.set(key,record);
            return route.fulfill({json:{createdAt:record.createdAt,updatedAt:record.updatedAt}});
          }
          return backups.has(key)?route.fulfill({json:backups.get(key)}):route.fulfill({status:404,json:{error:'connection_backup_not_found'}});
        }
        const data=name==='session'?{csrfToken:'fixture-csrf',username:'owner'}:name==='agents'?{agents:[{id:'PC',name:'Test PC',online:false,capabilities:[]},{id:'PC2',name:'Other PC',online:false,capabilities:[]}]}:name==='applications'?{applications:[]}:name==='databases'?{databases:[]}:{};
        return route.fulfill({json:data});
      }
      if(url.origin!==origin)return route.abort();
      const isPage=!name.includes('.'),file=isPage?'index.html':name;
      if(!isPage&&!/^[a-z-]+\.(js|css|svg)$/.test(file))return route.abort();
      const policy=file==='connection-backup-worker.js'?"default-src 'none'; script-src 'self' 'wasm-unsafe-eval'":`default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self' https: ${origin.replace('https:','wss:')}; img-src 'self' blob: data:; frame-src 'self' blob:; worker-src 'self'; base-uri 'none'; form-action 'self'`;
      return route.fulfill({contentType:file.endsWith('.html')?'text/html':file.endsWith('.js')?'text/javascript':file.endsWith('.css')?'text/css':'image/svg+xml',headers:{'Content-Security-Policy':policy},body:readFileSync(path.join(web,file))});
    });
    await page.goto(origin+'/consilium/agents/terminal?agent=PC');
    await page.locator('#terminal-backup-save').waitFor({state:'visible'});
    await page.evaluate(()=>{
      const scope={account:'owner',agentID:'PC'},item={id:'same',name:'Server',host:'127.0.0.1',port:22,username:'test',authentication:'password',password:'ssh-fixture-secret',remember:true,fingerprint:''};
      window.hakoTerminalLocal.save(scope,item,true);window.hakoTerminalLocal.save({...scope,agentID:'PC2'},{...item,password:'other-device'});
      window.hakoTerminal.updateAgents([{id:'PC',name:'Test PC',online:false},{id:'PC2',name:'Other PC',online:false}]);
    });
    const submitPassword=async(password,confirm=true)=>{
      await page.locator('#app-dialog-password').fill(password);
      if(confirm)await page.locator('#app-dialog-password-confirm').fill(password);
      await page.locator('#app-dialog-submit').click();
    };
    const status=page.locator('#terminal-backup-status');
    await page.locator('#terminal-backup-save').click();
    await page.locator('#app-dialog-cancel').click();assert.equal(calls.length,0);
    await page.locator('#terminal-backup-save').click();
    const row=page.locator('.backup-password-field').first(),bounds=await row.boundingBox();
    await row.click({position:{x:bounds.width-5,y:5}});
    assert.equal(await page.locator('#app-dialog-password').evaluate(element=>element===document.activeElement),true,'Clicking row padding focuses password');
    await page.locator('#app-dialog-password').fill('first-password');await page.locator('#app-dialog-password-confirm').fill('mismatch');
    await page.locator('#app-dialog-submit').click();await page.locator('#app-dialog-error').waitFor({state:'visible'});assert.equal(calls.length,0);
    if(process.env.SCREENSHOT_DIR){mkdirSync(process.env.SCREENSHOT_DIR,{recursive:true});await page.screenshot({path:path.join(process.env.SCREENSHOT_DIR,process.env.SCREENSHOT_NAME)});}
    await submitPassword('first-password');await status.filter({hasText:'已保存到后台'}).waitFor();
    const first=structuredClone(backups.get('terminal/PC'));assert.ok(!JSON.stringify(first).includes('ssh-fixture-secret'));
    await page.locator('#terminal-backup-save').click();await submitPassword('new-password');
    await status.filter({hasText:'已保存到后台'}).waitFor();
    assert.deepEqual(calls.map(x=>x.method),['PUT','PUT'],'Push never reads or validates the previous backup');
    assert.notEqual(first.envelope.salt,backups.get('terminal/PC').envelope.salt);
    await page.evaluate(()=>{
      const scope={account:'owner',agentID:'PC'},old=window.hakoTerminalLocal.load(scope).connections[0];
      window.hakoTerminalLocal.save(scope,{...old,password:'local-edit'});window.hakoTerminalLocal.save(scope,{...old,id:'local-only',name:'Local only'});
    });
    await page.locator('#terminal-backup-pull').click();await submitPassword('first-password',false);await status.filter({hasText:'密码错误'}).waitFor();
    assert.equal(await page.evaluate(()=>window.hakoTerminalLocal.load({account:'owner',agentID:'PC'}).connections[0].password),'local-edit');
    await page.locator('#terminal-backup-pull').click();await submitPassword('new-password',false);await status.filter({hasText:'已导入 1 个连接'}).waitFor();
    const result=await page.evaluate(()=>({one:window.hakoTerminalLocal.load({account:'owner',agentID:'PC'}),two:window.hakoTerminalLocal.load({account:'owner',agentID:'PC2'})}));
    assert.equal(result.one.connections.length,2);assert.equal(result.one.connections[0].password,'ssh-fixture-secret');assert.equal(result.two.connections[0].password,'other-device');assert.equal(sockets,0);
    await page.locator('#terminal-backup-pull').click();
    await page.evaluate(()=>window.hakoNavigation.navigate('/consilium/agents/terminal?agent=PC2'));
    assert.equal(await page.locator('#app-dialog').evaluate(element=>element.open),false);assert.equal(await page.locator('#app-dialog-password').inputValue(),'');
    await page.locator('#nav-workshop').click();await page.locator('#workshop-connection-open').click();
    await page.evaluate(()=>window.hakoWorkshopConnection.save({id:'workshop-one',name:'Workstation',address:location.origin,appId:'fixture-app',token:'workshop-secret'}));
    await page.locator('#workshop-backup-save').click();await submitPassword('workshop-password');
    await page.locator('#workshop-backup-status').filter({hasText:'已保存到后台'}).waitFor();
    await page.evaluate(()=>{const value=window.hakoWorkshopConnection.load();window.hakoWorkshopConnection.save({...value,token:'edited'});window.hakoWorkshopConnection.save({...value,id:'local-workshop'});});
    await page.locator('#workshop-backup-pull').click();await submitPassword('workshop-password',false);
    await page.locator('#workshop-backup-status').filter({hasText:'已导入 1 个连接'}).waitFor();
    const workshop=await page.evaluate(()=>({connections:window.hakoWorkshopConnection.list(),selected:window.hakoWorkshopConnection.load()}));
    assert.equal(workshop.connections.length,2);assert.equal(workshop.selected.token,'workshop-secret');assert.equal(backups.size,2);
    assert.equal(await page.locator('#app-dialog-password').inputValue(),'');assert.deepEqual(errors,[]);
    console.log('PASS: real worker/CSP, password dialog and row focus, unconditional password replacement, wrong-password atomicity, ID overwrite, device isolation, workshop backup, navigation cancellation, no automatic connection');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
