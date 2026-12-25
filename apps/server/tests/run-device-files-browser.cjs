const {chromium} = require('playwright');
const {createHash, randomUUID} = require('node:crypto');
const assert = require('node:assert/strict');
const path = require('node:path');
const web = path.resolve(__dirname, '../internal/server/web');
const hash = bytes => createHash('sha256').update(bytes).digest('hex');

(async () => {
  const browser = await chromium.launch({headless:true, executablePath:process.env.CHROME_BIN});
  try {
    const page = await browser.newPage({viewport:{width:1280,height:800}});
    const errors = [], calls = [];
    page.on('pageerror', e => errors.push(e.message));
    const agent = {id:'PC', keyId:'test', name:'Test PC', online:true, capabilities:[{name:'query.files.list',version:1}]};
    const entry = name => ({path:name, name, revision:hash(name), size:0, modifiedAt:1000, hidden:false, directory:false, readOnly:false, link:false});
    let data = Buffer.from('# Draft\r\n'), upload, receipt;
    const entries = [{...entry('Docs'), directory:true}, entry('readme.md'), {...entry('.hidden'), hidden:true}];
    function request({method, version, params:p}) {
      calls.push(method);
      assert.equal(version,1);
      switch(method) {
        case 'query.files.list': return {root:'Root', path:p.path, truncated:false, entries:p.path ? [] :
          entries.filter(e => (p.showHidden || !e.hidden) && e.name.includes(p.query))};
        case 'query.files.read': return {revision:hash(data), size:data.length, encoding:'utf8', data:data.toString('base64'), editable:true};
        case 'action.files.write.begin': assert.equal(p.revision,hash(data)); upload=Buffer.alloc(0); return {offset:0};
        case 'action.files.write.chunk': upload=Buffer.concat([upload,Buffer.from(p.data,'base64')]); return {offset:upload.length};
        case 'action.files.write.commit':
          data=upload; receipt={requestId:p.requestId,path:'readme.md',state:'completed',revision:hash(data)};
          return {...receipt,state:'unknown'};
        case 'query.files.operation': assert.equal(p.requestId,receipt.requestId); return receipt;
        case 'action.files.mutate':
          if (p.operation === 'createFile') entries.push(entry(p.name));
          else {
            const index=entries.findIndex(e => e.path===p.path);
            assert.equal(p.revision,entries[index].revision);
            if (p.operation === 'delete') entries.splice(index,1);
            else entries[index]=entry(p.name);
          }
          return {requestId:p.requestId,path:p.path,state:'completed'};
        default: throw new Error(method);
      }
    }
    await page.route('**/*', route => {
      const req = route.request(), url = new URL(req.url());
      if (url.pathname.endsWith('/session')) return route.fulfill({json:{username:'Test',csrfToken:'test'}});
      if (url.pathname.endsWith('/api/agents')) return route.fulfill({json:{agents:[agent]}});
      if (url.pathname.endsWith('/PC/requests')) {
        assert.equal(req.headers()['x-csrf-token'],'test');
        return route.fulfill({json:{result:request(req.postDataJSON())}});
      }
      const name = path.basename(url.pathname);
      if (/^[a-z-]+\.(js|css|svg)$/.test(name)) return route.fulfill({path:path.join(web,name)});
      return route.fulfill({path:path.join(web,'index.html')});
    });
    await page.goto('https://' + randomUUID() + '.invalid/consilium/agents/overview');
    const click = selector => page.locator(selector).click({timeout:5000});
    await page.locator('#agent-list').getByText('文件管理').click();
    await click('.files-folder');
    await page.getByText('此目录为空').waitFor();
    await click('#files-path button:first-child');
    await click('#files-hidden');
    await page.locator('#files-rows').getByText('.hidden').waitFor();
    await page.locator('#files-search label').first().click({position:{x:5,y:10}});
    assert.equal(await page.evaluate(()=>document.activeElement.id),'files-query');
    await page.fill('#files-query','readme'); await click('#files-find');
    await page.locator('#files-clear').waitFor();
    assert.equal(await page.locator('#files-rows tr').count(),1);
    await click('.files-file');
    await page.fill('#files-text','# Update\n');
    await click('#files-preview');
    assert.equal(await page.locator('#files-markdown h1').textContent(),'Update');
    await click('#files-back'); await click('#app-dialog-cancel');
    await click('#files-save'); await click('#files-check');
    await page.waitForFunction(()=>document.getElementById('files-state').textContent==='操作已完成');
    assert.equal(data.toString(),'# Update\r\n');
    assert.equal(calls.filter(v => v==='action.files.write.commit').length,1);
    await click('#files-back'); await click('#files-clear');
    await click('#files-new'); await page.fill('#app-dialog-input','new.txt'); await click('#app-dialog-submit');
    await page.locator('tr').filter({hasText:'new.txt'}).getByText('重命名').click();
    await page.fill('#app-dialog-input','done.txt'); await click('#app-dialog-submit');
    const remove = page.locator('tr').filter({hasText:'done.txt'}).getByText('删除');
    await remove.click(); await click('#app-dialog-cancel'); await remove.click(); await click('#app-dialog-submit');
    await remove.waitFor({state:'detached'});
    assert.equal(calls.filter(v => v==='action.files.mutate').length,3);
    assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth <= innerWidth),true);
    await page.evaluate(()=>loggedIn(false));
    assert.equal(await page.locator('#files-rows tr').count(),0);
    assert.deepEqual(errors,[]);
    console.log('PASS: device files browsing, search, editing, receipt recovery, create, rename, delete and logout.');
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
