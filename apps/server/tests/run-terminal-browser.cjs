const {chromium}=require('playwright');
const assert=require('node:assert/strict');
const {readFileSync,mkdirSync}=require('node:fs');
const path=require('node:path'),{randomUUID}=require('node:crypto');
const web=path.resolve(__dirname,'../internal/server/web');
const notifications=path.resolve(__dirname,'../web/notifications/dist/web');
(async()=>{
  const browser=await chromium.launch({headless:true,...(process.env.CHROME_BIN?{executablePath:process.env.CHROME_BIN}:{})});
  try{
    const page=await browser.newPage({viewport:{width:1440,height:1000}}),errors=[],requests=[],documents=[];
    let inventory=[{id:'PC',name:'N100',online:true,lastSeen:new Date().toISOString(),keyId:'test-key',publicKeyPem:'fixture',capabilities:[]},{id:'PC2',name:'DevBox',online:true,capabilities:[]}];
    const origin='https://'+randomUUID()+'.invalid';
    page.on('pageerror',error=>errors.push(String(error)));
    page.on('console',message=>{if(message.type()==='error')errors.push(message.text());});
    await page.addInitScript(()=>{
      window.documentIdentity=crypto.randomUUID();
      window.EventSource=class { close(){} };
      window.terminalSockets=[];
      class Socket {
        constructor(url){this.url=url;this.sent=[];this.bufferedAmount=0;this.readyState=0;window.terminalSockets.push(this);setTimeout(()=>{if(this.readyState!==3){this.readyState=1;this.onopen?.();}},5);}
        emit(data){setTimeout(()=>{if(this.readyState===1)this.onmessage?.({data});},5);}
        send(data){
          this.sent.push(typeof data==='string'?JSON.parse(data):Array.from(data));
          if(typeof data==='string'){
            const frame=JSON.parse(data);
            if(frame.csrfToken){this.emit('terminal_transport_ready');return;}
            if(frame.host){
              if(!frame.fingerprint)this.emit(JSON.stringify({type:'ssh_host_key',fingerprint:'SHA256:'+btoa(String.fromCharCode(...new Uint8Array(32)) ).replace(/=+$/,'')}));
              else if(frame.probe)this.emit('ssh_tested');
              else {this.emit('ssh_ready');this.emit(new TextEncoder().encode('\x1b[32mConnected to Kage\x1b[0m\r\n中文输出 · shell ready\r\n$ ').buffer);}
            }
          }else this.emit(data.buffer.slice(data.byteOffset,data.byteOffset+data.byteLength));
        }
        close(){this.readyState=3;setTimeout(()=>this.onclose?.(),0);}
      }
      window.WebSocket=Socket;
    });
    await page.route('**/*',route=>{
      const url=new URL(route.request().url()),name=url.pathname.split('/').pop();
      if(route.request().isNavigationRequest()&&route.request().frame()===page.mainFrame())documents.push(url.pathname);
      if(url.pathname.startsWith('/consilium/api/')){
        requests.push({path:url.pathname,body:route.request().postData()});
        const data=url.pathname.endsWith('/session')?{csrfToken:'browser-csrf-fixture',username:'Test administrator'}:
          url.pathname.endsWith('/agents')?{agents:inventory}:
          url.pathname.endsWith('/applications')?{applications:[]}:
          url.pathname.endsWith('/system/databases')?{databases:[]}:
          url.pathname.includes('/investment/')?{tables:{}}:
          url.pathname.endsWith('/notifications/overview')?{channels:[],activity:[],recentMessages:[],receivedToday:0,sentToday:0,failedToday:0,webhooks:0}:
          url.pathname.endsWith('/channels/wechat')?{connection:null}:
          url.pathname.endsWith('/channels/apns')?{devices:[],bundleIds:[]}:
          url.pathname.endsWith('/bots')?[]:{};
        return route.fulfill({json:data});
      }
      if(url.pathname.startsWith('/consilium/notifications-ui/')){
        const name=url.pathname.slice('/consilium/notifications-ui/'.length)||'index.html';
        return route.fulfill({contentType:name.endsWith('.js')?'text/javascript':name.endsWith('.css')?'text/css':name.endsWith('.svg')?'image/svg+xml':'text/html',body:readFileSync(path.join(notifications,name))});
      }
      if(!name.includes('.'))return route.fulfill({contentType:'text/html',headers:{'Content-Security-Policy':`default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self' https: ${origin.replace('https:','wss:')}; img-src 'self' blob: data:; frame-src 'self' blob:; base-uri 'none'; form-action 'self'`},body:readFileSync(path.join(web,'index.html'))});
      if(/^[a-z-]+\.(js|css|svg)$/.test(name))return route.fulfill({contentType:name.endsWith('.js')?'text/javascript':name.endsWith('.css')?'text/css':'image/svg+xml',body:readFileSync(path.join(web,name))});
      return route.abort();
    });
    await page.goto(origin+'/consilium/agents');
    const documentIdentity=await page.evaluate(()=>window.documentIdentity);
    await page.locator('#nav-agents-terminal').click();
    await page.waitForURL('**/consilium/agents/terminal');
    assert.equal(await page.locator('#nav-agents-terminal').getAttribute('aria-current'),'page');
    assert.equal(await page.locator('dialog#terminal-workspace').count(),0,'Terminal is an inline second-level page');
    const terminalURL=page.url();
    await page.locator('#nav-agents .nav-group-arrow').click();
    assert.equal(await page.locator('#agents-subnav').isVisible(),false);
    assert.equal(page.url(),terminalURL);
    await page.locator('#nav-agents').press('Enter');
    assert.equal(await page.locator('#agents-subnav').isVisible(),true);
    assert.equal(page.url(),terminalURL);
    await page.locator('#terminal-agent').selectOption('PC2');
    await page.waitForURL('**/consilium/agents/terminal?agent=PC2');
    await page.locator('#terminal-agent').selectOption('PC');
    await page.waitForURL('**/consilium/agents/terminal?agent=PC');
    const workspace=page.locator('#terminal-workspace'),editor=page.locator('#terminal-editor');
    await page.getByRole('button',{name:'＋ 新增连接'}).click();
    await page.locator('#terminal-name').fill('本机 SSH');await page.locator('#terminal-username').fill('developer');
    await page.locator('#terminal-password').fill('browser-fixture-password');
    await editor.getByRole('button',{name:'保存',exact:true}).click();
    assert.equal(await page.evaluate(()=>window.terminalSockets.length),0,'Saving must not contact SSH or backend');
    const stored=await page.evaluate(()=>JSON.parse(localStorage.getItem(Object.keys(localStorage).find(k=>k.startsWith('sora.terminal.')))));
    assert.equal(stored.connections[0].password,'');
    await page.locator('.terminal-connection-actions').getByRole('button',{name:'连接',exact:true}).click();
    assert.equal(await editor.isVisible(),true);await page.locator('#terminal-password').fill('browser-fixture-password');
    await editor.getByRole('button',{name:'保存并连接'}).click();
    await page.locator('#terminal-trust').waitFor({state:'visible',timeout:10000}).catch(async error=>{
      console.error(JSON.stringify({errors,status:await page.locator('#terminal-status').textContent(),editorError:await page.locator('#terminal-editor-error').textContent(),sockets:await page.evaluate(()=>window.terminalSockets.length)}));throw error;
    });
    assert.equal(await page.evaluate(()=>window.terminalSockets.length),1);
    await page.goBack();await page.waitForURL('**/consilium/agents/terminal?agent=PC2');
    assert.equal(await page.locator('#terminal-trust').isVisible(),false,'Trust prompts belong to their selected device');
    await page.goForward();await page.waitForURL('**/consilium/agents/terminal?agent=PC');
    await page.locator('#terminal-trust').waitFor({state:'visible'});
    await page.getByRole('button',{name:'信任并继续'}).click();
    await page.waitForFunction(()=>document.getElementById('terminal-status').textContent==='已连接');
    await page.waitForFunction(()=>document.querySelector('.terminal-pane:not([hidden])')?.textContent.includes('中文输出'));
    await page.keyboard.type('pwd');await page.keyboard.press('Enter');
    assert.ok(await page.evaluate(()=>window.terminalSockets.at(-1).sent.filter(Array.isArray).flat().includes(13)));
    await page.evaluate(()=>{
      const clipboard=new DataTransfer();clipboard.setData('text/plain','echo pasted\r');
      document.querySelector('.terminal-pane:not([hidden]) .xterm-helper-textarea').dispatchEvent(new ClipboardEvent('paste',{clipboardData:clipboard,bubbles:true,cancelable:true}));
    });
    await page.waitForFunction(()=>new TextDecoder().decode(new Uint8Array(window.terminalSockets.at(-1).sent.filter(Array.isArray).flat())).includes('echo pasted\r'));
    assert.ok((await page.evaluate(()=>window.terminalSockets.map(s=>s.url))).every(url=>!url.includes('?')&&!url.includes('password')));
    for(const width of [1280,1920,1440]){
      await page.setViewportSize({width,height:1000});await page.waitForTimeout(80);
      assert.equal(await page.evaluate(()=>document.getElementById('terminal-workspace').scrollWidth<=document.getElementById('terminal-workspace').clientWidth),true);
    }
    // Add another shell from the same saved connection, preserving the first.
    await page.locator('.terminal-connection-actions').getByRole('button',{name:'连接',exact:true}).click();
    await page.locator('#terminal-password').fill('second-fixture-password');await editor.getByRole('button',{name:'保存并连接'}).click();
    await page.waitForFunction(()=>window.terminalSockets.length===3&&document.getElementById('terminal-status').textContent==='已连接');
    assert.equal(await page.getByRole('tab').count(),2);
    await page.getByRole('tab').first().click();
    await page.keyboard.type('first-shell');
    assert.ok(await page.evaluate(()=>new TextDecoder().decode(new Uint8Array(window.terminalSockets[1].sent.filter(Array.isArray).flat())).includes('first-shell')));
    assert.ok(!await page.evaluate(()=>new TextDecoder().decode(new Uint8Array(window.terminalSockets[2].sent.filter(Array.isArray).flat())).includes('first-shell')));
    await page.locator('#terminal-agent').selectOption('PC2');
    await page.waitForURL('**/consilium/agents/terminal?agent=PC2');
    assert.equal(await page.locator('.terminal-connection').count(),0,'Device connection settings are isolated');
    assert.equal(await page.evaluate(()=>window.terminalSockets.filter(s=>s.readyState===1).length),2);
    await page.locator('#terminal-agent').selectOption('PC');
    await page.waitForURL('**/consilium/agents/terminal?agent=PC');
    assert.equal(await page.getByRole('tab').count(),2);
    await page.getByRole('tab').first().click();
    await page.locator('#nav-agents-overview').click();
    assert.equal(await page.evaluate(()=>window.terminalSockets.filter(s=>s.readyState===1).length),2);
    // Navigate all primary sections, including notification links inside its React frame.
    for(const [parent,id] of [[null,'nav-applications'],['nav-investment','nav-investment-overview'],[null,'nav-investment-accounts'],['nav-system','nav-system-data'],[null,'nav-workshop'],['nav-notifications','nav-notifications-overview']]){
      if(parent){
        const before=page.url();
        await page.locator('#'+parent).click();
        assert.equal(page.url(),before,'Parent menus only expand');
        assert.equal(await page.locator('#'+parent).getAttribute('aria-expanded'),'true');
      }
      await page.locator('#'+id).click();
      assert.equal(await page.evaluate(()=>window.documentIdentity),documentIdentity);
      assert.equal(await page.evaluate(()=>window.terminalSockets.filter(s=>s.readyState===1).length),2);
      assert.equal(await page.locator('#terminal-resume').isVisible(),true);
    }
    const frame=page.frameLocator('#notifications-frame');
    await frame.getByRole('button',{name:'配置渠道',exact:true}).click();
    await page.waitForURL('**/consilium/notifications/channels');
    assert.equal(await page.evaluate(()=>window.documentIdentity),documentIdentity);
    await page.goBack();await page.waitForURL('**/consilium/notifications/overview');
    await page.goForward();await page.waitForURL('**/consilium/notifications/channels');
    await page.locator('#terminal-resume').click();
    await page.keyboard.type('after-navigation');
    await page.waitForFunction(()=>new TextDecoder().decode(new Uint8Array(window.terminalSockets[1].sent.filter(Array.isArray).flat())).includes('after-navigation'));
    // Data continues to arrive through the original connection while its workspace is hidden.
    await page.locator('#nav-agents-overview').click();
    await page.evaluate(()=>window.terminalSockets[1].emit(new TextEncoder().encode('\r\nbackground output preserved\r\n').buffer));
    await page.waitForURL('**/consilium/agents/overview');
    assert.equal(await page.locator('#nav-agents-overview').getAttribute('aria-current'),'page');
    assert.equal(await page.locator('#page-title').textContent(),'设备管理 · 总览');
    await page.locator('#terminal-resume').click();
    await page.waitForFunction(()=>document.querySelector('.terminal-pane:not([hidden])')?.textContent.includes('background output preserved'));
    assert.deepEqual(documents,['/consilium/agents'],'SPA navigation must not load another top-level document');
    if(process.env.TERMINAL_SCREENSHOT_DIR){
      mkdirSync(process.env.TERMINAL_SCREENSHOT_DIR,{recursive:true});
      const d=new Date(),p=(v,n=2)=>String(v).padStart(n,'0');
      const stamp=`${d.getFullYear()}${p(d.getMonth()+1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}-${p(d.getMilliseconds(),3)}`;
      const file=path.join(process.env.TERMINAL_SCREENSHOT_DIR,`${stamp}-${randomUUID().slice(0,8)}-sora-terminal.png`);
      await page.screenshot({path:file,fullPage:true});console.log('Screenshot: '+file);
    }
    await page.locator('.terminal-tab-close').first().click();
    if(await page.getByRole('tab').count()!==1)console.error(JSON.stringify({errors,status:await page.locator('#terminal-status').textContent(),tabs:await page.locator('#terminal-tabs').textContent()}));
    assert.equal(await page.getByRole('tab').count(),1);
    assert.equal(await page.evaluate(()=>window.terminalSockets[2].readyState),1);
    await page.getByRole('button',{name:'＋ 新增连接'}).click();
    await page.locator('#terminal-name').fill('连接测试');await page.locator('#terminal-username').fill('developer');
    await page.locator('#terminal-password').fill('probe-fixture-password');await page.locator('#terminal-remember').check();
    assert.equal(await page.locator('#terminal-authentication,#terminal-private-key,#terminal-passphrase').count(),0);
    await page.getByRole('button',{name:'测试连接',exact:true}).click();await page.locator('#terminal-trust').waitFor({state:'visible'});
    await page.getByRole('button',{name:'信任并继续'}).click();await page.waitForFunction(()=>document.getElementById('terminal-status').textContent.includes('测试成功'));
    const probe=await page.evaluate(()=>window.terminalSockets.at(-1).sent.find(x=>x.host));assert.equal(probe.authentication,'password');assert.equal(probe.probe,true);assert.ok(!('privateKeyPath' in probe));
    await page.reload();await page.locator('#terminal-agent').waitFor({state:'visible'});
    await page.waitForFunction(()=>!document.getElementById('terminal-add').disabled);
    assert.equal(await page.locator('.terminal-connection').count(),2);assert.equal(await page.evaluate(()=>window.terminalSockets.length),0);
    await page.locator('.terminal-connection').first().getByRole('button',{name:'连接',exact:true}).click();
    await page.locator('#terminal-password').fill('logout-fixture-password');await editor.getByRole('button',{name:'保存并连接'}).click();
    await page.waitForFunction(()=>document.getElementById('terminal-status').textContent==='已连接');
    await page.evaluate(()=>loggedIn(false));assert.equal(await workspace.isVisible(),false);
    assert.equal(await page.evaluate(()=>window.terminalSockets.every(socket=>socket.readyState===3)),true);
    assert.equal(await page.locator('.terminal-pane').count(),0);
    assert.ok(requests.every(r=>!r.body?.includes('browser-fixture-password')),'Connection saving must not upload passwords');
    await page.goto(origin+'/consilium/agents/terminal?agent=missing');
    await page.waitForFunction(()=>document.getElementById('terminal-status').textContent.includes('不存在'));
    assert.equal(await page.locator('#terminal-add').isDisabled(),true);
    assert.equal(await page.evaluate(()=>window.terminalSockets.length),0);
    inventory=[];
    await page.goto(origin+'/consilium/agents/terminal');
    await page.waitForFunction(()=>document.getElementById('terminal-status').textContent.includes('还没有设备'));
    assert.equal(await page.locator('#terminal-agent').isDisabled(),true);
    assert.equal(await page.locator('#terminal-add').isDisabled(),true);
    assert.equal(await page.evaluate(()=>window.terminalSockets.length),0);
    assert.deepEqual(errors,[]);
    console.log('PASS: expandable parent menus, inline terminal second-level page, device selection, SPA history, persistent SSH input/output, local settings isolation, real xterm rendering, paste, resize, independent shells, reload and logout.');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
