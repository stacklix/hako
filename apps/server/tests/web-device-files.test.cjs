const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {createHash, webcrypto} = require('node:crypto');
const vm = require('node:vm');
const source = readFileSync(new URL('../internal/server/web/device-files.js', 'file://' + __filename), 'utf8');
const files = vm.runInNewContext(source.split('window.hakoFiles =')[0] + '\ndeviceFileProtocol',
  {crypto:webcrypto, TextEncoder, TextDecoder, atob, btoa});
const digest = data => createHash('sha256').update(data).digest('hex');
const revision = digest('test');
const entry = {path:'d/test', name:'test', directory:false, link:false, hidden:false, readOnly:false, size:4, modifiedAt:10, revision};

test('file pages only accept direct children and advancing offsets', () => {
  const page = {root:'root', path:'d', entries:[entry], nextOffset:1, truncated:false};
  assert.equal(files.page(page, 'd', 0), page);
  for (const name of ['COM1.txt', 'LPT²', 'NUL .txt', 'x.', '../x', 'dir\\file', 'x:ads', '', '\x00'])
    assert.equal(files.validName(name), false);
  for (const invalid of [{path:'other'}, {nextOffset:0}, {entries:[entry, entry], nextOffset:2},
    {entries:[{...entry, path:'other/test'}]}, {entries:[{...entry, revision:'bad'}]}])
    assert.throws(() => files.page({...page,...invalid}, 'd', 0));
});

test('read and save retain UTF encodings, BOM, CRLF and chunk boundaries', async () => {
  for (const encoding of ['utf8','utf8-bom','utf16-le','utf16-be']) {
    const text = 'x'.repeat(8191) + '文件💡\r\n';
    const format = value => {
      if (encoding.startsWith('utf8')) return Buffer.from((encoding === 'utf8' ? '' : '\ufeff') + value);
      const bytes = Buffer.from('\ufeff' + value, 'utf16le');
      return encoding === 'utf16-be' ? bytes.swap16() : bytes;
    };
    const data = format(text), revision = digest(data);
    const doc = await files.read(async (method, p) => {
      assert.equal(method,'query.files.read');
      if (p.offset) assert.equal(p.revision, revision);
      const chunk = data.subarray(p.offset, p.offset + 8192);
      return {size:data.length, encoding, revision, editable:true, data:chunk.toString('base64'),
        nextOffset:p.offset + chunk.length < data.length ? p.offset + chunk.length : null};
    }, entry.path);
    assert.equal(doc.text,text.replace('\r\n','\n'));
    let saved = Buffer.alloc(0);
    const expected = format(text + 'new');
    const result = await files.upload(async (method, p) => {
      if (method === 'action.files.write.begin') {
        assert.equal(p.revision,revision); assert.equal(p.sha256,digest(expected)); assert.equal(p.encoding,encoding);
      } else {
        assert.equal(method,'action.files.write.chunk'); assert.equal(p.offset,saved.length);
        saved = Buffer.concat([saved, Buffer.from(p.data,'base64')]);
      }
      return {offset:saved.length};
    }, webcrypto.randomUUID(), entry.path, doc, doc.text + 'new');
    assert.deepEqual(saved, expected);
    assert.equal(result,digest(expected));
  }
});

test('bad reads, oversized edits and uncertain or mismatched receipts are rejected', async () => {
  const part = {size:4, encoding:'utf8', revision, editable:true, data:btoa('test')};
  for (const invalid of [{data:btoa('fake')}, {nextOffset:4}, {size:300000}, {encoding:'utf16-be'}, {size:5}])
    await assert.rejects(files.read(async () => ({...part,...invalid}), entry.path));
  await assert.rejects(files.upload(null, '', '', {...part,endings:[]}, 'a'.repeat(262145)), /256 KB/);
  const id = webcrypto.randomUUID(), receipt = {requestId:id, state:'completed', path:entry.path, revision};
  files.receipt(receipt,id,entry.path,revision);
  for (const change of [{state:'unknown'}, {path:'other'}, {requestId:'bad'}, {revision:digest('other')}])
    assert.throws(() => files.receipt({...receipt,...change}, id, entry.path, revision));
});
