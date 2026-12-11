const {chromium}=require('playwright-core');
const assert=require('node:assert/strict');
const {readFileSync,mkdirSync}=require('node:fs');
const path=require('node:path');
const web=path.resolve(__dirname,'../internal/server/web');
(async()=>{
  const browser=await chromium.launch({headless:true,...(process.env.CHROME_BIN?{executablePath:process.env.CHROME_BIN}:{})});
  try{
    const context=await browser.newContext({viewport:{width:1440,height:1000}}),page=await context.newPage();
    page.setDefaultTimeout(10000);
    const origin='https://send.invalid',app={id:'app',name:'Sora',path:'C:/Code/sora'},sends=[],errors=[];
    let held, mode='hold', entries=[],received;
    const heldRequest=new Promise(resolve=>{received=resolve;});
    page.on('pageerror',error=>errors.push(String(error)));
    await context.addInitScript(()=>{
      if(window.top!==window)return;
      localStorage.setItem('hako.workshop.connection.v1',JSON.stringify({id:'PC',name:'Test workstation',address:location.origin+'/agent/',appId:'fixture-app',token:'fixture-token'}));
      // Keep the fixture's SSE connection open like a live Agent. Commands and
      // history still use the actual browser HTTP path mocked below.
      const fetchHTTP=window.fetch.bind(window);
      window.fetch=(input,init)=>{
        if(new URL(String(input),location.href).pathname==='/agent/workshop/v1/browser/events') {
          let closed=false;
          return Promise.resolve(new Response(new ReadableStream({
            start(controller){init.signal.addEventListener('abort',()=>{if(!closed){closed=true;controller.close();}},{once:true});},
            cancel(){closed=true;}
          }),{headers:{'Content-Type':'text/event-stream'}}));
        }
        return fetchHTTP(input,init);
      };
    });
    const operation={id:'operation',threadId:'thread',state:'completed'};
    await context.route('**/*',async route=>{
      const url=new URL(route.request().url()),name=url.pathname.split('/').pop();
      if(url.origin!==origin)return route.abort();
      if(url.pathname.startsWith('/consilium/api/'))return route.fulfill({json:name==='session'?{username:'owner',csrfToken:'fixture-csrf'}:name==='agents'?{agents:[]}:name==='applications'?{applications:[]}:name==='databases'?{databases:[]}: {}});
      if(url.pathname==='/agent/workshop/v1/browser'){
        const frame=route.request().postDataJSON();let result={};
        if(frame.method==='connection.open')result={protocol:'hako.workshop/1',computerId:'PC'};
        if(frame.method==='applications.list')result={applications:[app],sessions:[{id:'thread',title:'消息发送验收',applicationId:'app',cwd:app.path,state:'completed',lastSentAt:Math.floor(Date.now()/1000)}],nextCursor:null};
        if(frame.method==='models.list')result={models:[]};
        if(frame.method==='commands.list')result={tasks:[]};
        if(frame.method==='sidechat.list')result={sessions:[],nextCursor:null};
        if(frame.method==='history.read')result={entries,artifacts:[],nextCursor:null};
        if(frame.method==='operation.read')result={cursor:1,events:entries,operation,approvals:[],artifacts:[],followups:[]};
        if(frame.method==='turn.start'){
          sends.push(frame.params);
          if(mode==='hold'){held=route;received();return;}
          if(mode==='fail')return route.fulfill({json:{kind:'failure',id:frame.id,error:{code:'workshop_timeout',message:'fixture disconnected'}}});
          entries.push({id:frame.params.requestId,kind:'item',role:'user',text:frame.params.message,questionId:frame.params.questionId});
          result=operation;
        }
        return route.fulfill({json:{kind:'result',id:frame.id,result}});
      }
      const file=!name.includes('.')?'index.html':name;
      if(!/^(?:index\.html|[a-z-]+\.(?:js|css|svg))$/.test(file))return route.abort();
      return route.fulfill({contentType:file.endsWith('.js')?'text/javascript':file.endsWith('.css')?'text/css':file.endsWith('.svg')?'image/svg+xml':'text/html',body:readFileSync(path.join(web,file))});
    });
    await page.goto(origin+'/consilium/workshop');
    await page.waitForFunction(()=>window.hakoWorkshop&&document.body.classList.contains('is-authenticated'));
    await page.evaluate(()=>window.hakoWorkshop.start());
    await page.locator('#workshop-tab-all').click();
    await page.locator('.workshop-session').filter({hasText:'消息发送验收'}).click();
    await page.waitForFunction(()=>!document.getElementById('workshop-send').disabled);
    await page.locator('#workshop-more-toggle').click();
    await page.getByRole('button',{name:'会话设置',exact:true}).click();
    const delivery=page.locator('#workshop-delivery');
    assert.equal(await delivery.inputValue(),'');
    await delivery.selectOption('steer');assert.equal(await delivery.inputValue(),'steer');
    await delivery.selectOption('queue');assert.equal(await delivery.inputValue(),'queue');
    await page.getByRole('button',{name:'关闭会话设置'}).click();
    await page.locator('#workshop-message').fill('保留草稿');
    const png=await page.evaluate(()=>{const canvas=document.createElement('canvas');canvas.width=32;canvas.height=32;canvas.getContext('2d').fillRect(0,0,32,32);return canvas.toDataURL('image/png').split(',')[1];});
    await page.locator('#workshop-files').setInputFiles({name:'draft.png',mimeType:'image/png',buffer:Buffer.from(png,'base64')});
    const attachment=page.locator('#workshop-attachments .workshop-attachment');
    await attachment.getByRole('button',{name:'查看图片：draft.png'}).click();
    await page.locator('#workshop-preview-dialog[open]').waitFor();
    const image=page.frameLocator('#workshop-preview-frame').locator('img');
    await image.waitFor();assert.ok(await image.evaluate(el=>el.complete&&el.naturalWidth>0));
    assert.equal(await page.locator('#workshop-message').inputValue(),'保留草稿');assert.equal(sends.length,0);
    await page.locator('#workshop-preview-close').click();
    await attachment.getByRole('button',{name:'查看图片：draft.png'}).focus();await page.keyboard.press('Enter');
    await page.locator('#workshop-preview-dialog[open]').waitFor();await page.keyboard.press('Escape');
    await attachment.getByRole('button',{name:'移除 draft.png'}).click();
    assert.equal(await page.locator('#workshop-preview-dialog').evaluate(el=>el.open),false);
    assert.equal(await page.locator('#workshop-attachments img').count(),0);assert.equal(sends.length,0);
    const planMode=page.getByRole('checkbox',{name:'计划模式',exact:true});
    assert.equal(await planMode.isChecked(),false);
    await page.getByText('计划模式',{exact:true}).click();
    assert.equal(await planMode.isChecked(),true,'Clicking the label toggles the checkbox');
    const attachBox=await page.locator('#workshop-attach').boundingBox(),planBox=await planMode.boundingBox();
    assert.ok(planBox.x>=attachBox.x+attachBox.width,'Plan mode is to the right of the image button');
    await page.locator('#workshop-message').fill('回车后立即出现');
    await page.locator('#workshop-message').press('Enter');
    await page.locator('#workshop-transcript .workshop-message.user').filter({hasText:'回车后立即出现'}).waitFor();
    assert.equal(await page.locator('#workshop-message').inputValue(),'');
    assert.match(await page.locator('.workshop-message-delivery').innerText(),/发送中/);
    await heldRequest;
    assert.equal(sends.length,1);
    assert.equal(sends[0].collaborationMode,'plan');
    // The real HTTP response is still held: the user row must already be visible.
    const frame=held.request().postDataJSON();
    await held.fulfill({json:{kind:'failure',id:frame.id,error:{code:'workshop_timeout',message:'工坊连接已中断，请核对发送结果。'}}});
    await page.locator('#workshop-transcript #workshop-retry').waitFor();
    assert.match(await page.locator('.workshop-message-delivery').innerText(),/发送结果待确认/);
    if(process.env.SCREENSHOT_DIR){
      await page.evaluate(()=>{document.getElementById('terminal-resume').hidden=false;document.getElementById('terminal-global-count').textContent='2 个活动会话';});
      mkdirSync(process.env.SCREENSHOT_DIR,{recursive:true});
      await page.screenshot({path:path.join(process.env.SCREENSHOT_DIR,process.env.SCREENSHOT_NAME)});
    }
    await planMode.uncheck();
    mode='accept';await page.locator('#workshop-transcript #workshop-retry').click();
    await page.waitForFunction(()=>!document.querySelector('.workshop-message-delivery'));
    assert.equal(sends.length,2);assert.equal(sends[0].requestId,sends[1].requestId);
    assert.equal(sends[1].collaborationMode,'plan','Retry preserves the original mode');
    assert.equal(await page.locator('#workshop-transcript .workshop-message.user').count(),1);
    // The retry button moved into the message remains usable after another render.
    mode='fail';await page.locator('#workshop-message').fill('第二条重试');await page.locator('#workshop-message').press('Enter');
    await page.locator('#workshop-transcript #workshop-retry').waitFor();
    mode='accept';await page.locator('#workshop-transcript #workshop-retry').click();
    await page.waitForFunction(()=>!document.querySelector('.workshop-message-delivery'));
    assert.equal(await page.locator('#workshop-transcript .workshop-message.user').count(),2);
    assert.equal(sends[2].requestId,sends[3].requestId);
    assert.equal(sends[2].collaborationMode,'default');assert.equal(sends[3].collaborationMode,'default');
    entries.push({id:'clarification',kind:'item',role:'assistant',text:'实现前需要确认两个细节。',questionId:'clarification-group',questions:[
      {title:'这次优先完善哪个部分？',options:['会话体验','原型预览']},
      {title:'还有哪些交互细节需要保留？',options:[]}
    ]});
    await page.locator('#workshop-refresh').click();
    const questionPanel=page.locator('#workshop-question-panel'),answer=page.locator('#workshop-question-answer');
    await questionPanel.waitFor();
    await page.locator('#workshop-message').fill('我正在编辑的下一条消息');
    await page.locator('#workshop-files').setInputFiles({name:'draft.png',mimeType:'image/png',buffer:Buffer.from(png,'base64')});
    await page.locator('#workshop-attachments img').waitFor();
    await planMode.check();
    await questionPanel.getByRole('button',{name:'会话体验',exact:true}).click();
    await questionPanel.getByRole('button',{name:'下一个问题'}).click();
    await answer.fill('保留输入草稿和图片，回答单独发送。');
    await page.locator('#workshop-refresh').click();
    assert.equal(await answer.inputValue(),'保留输入草稿和图片，回答单独发送。');
    await questionPanel.getByRole('button',{name:'上一个问题'}).click();
    assert.equal(await answer.inputValue(),'会话体验');
    await questionPanel.getByRole('button',{name:'原型预览',exact:true}).click();
    await questionPanel.getByRole('button',{name:'会话体验',exact:true}).click();
    assert.equal(await answer.inputValue(),'会话体验','Options remain clickable after redraws');
    await questionPanel.getByRole('button',{name:'下一个问题'}).click();
    const panelBounds=await questionPanel.boundingBox(),composeBounds=await page.locator('#workshop-compose').boundingBox();
    assert.ok(Math.abs(panelBounds.y+panelBounds.height-composeBounds.y)<2,'Questions are pinned directly above the composer');
    await page.locator('#workshop-transcript').evaluate(element=>element.scrollTop=0);
    assert.equal((await questionPanel.boundingBox()).y,panelBounds.y,'Scrolling messages cannot move the pinned questions');
    if(process.env.SCREENSHOT_DIR){
      mkdirSync(process.env.SCREENSHOT_DIR,{recursive:true});
      await page.screenshot({path:path.join(process.env.SCREENSHOT_DIR,process.env.SCREENSHOT_NAME.replace('.png','-questions.png'))});
    }
    const before=sends.length;
    await page.locator('#workshop-question-send').click();
    await page.waitForFunction(()=>document.getElementById('workshop-question-panel').hidden);
    assert.equal(sends.length,before+1);
    assert.equal(sends.at(-1).questionId,'clarification-group');
    assert.match(sends.at(-1).message,/会话体验.*\n.*\n.*保留输入草稿和图片/s);
    assert.deepEqual(sends.at(-1).imageIds,[]);
    assert.equal(await page.locator('#workshop-message').inputValue(),'我正在编辑的下一条消息');
    assert.equal(await page.locator('#workshop-attachments img').count(),1);
    assert.deepEqual(errors,[]);
    console.log('PASS: instant sending, inline retry, plan checkbox, frozen modes, pinned question pagination, independent answers, draft and image preservation');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
