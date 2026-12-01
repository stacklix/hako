import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { dispatch } from './engine.js';
import { build } from 'esbuild';
import { resolve } from 'node:path';
import { createRequire } from 'node:module';

// The independent official implementation is used only for verification, never shipped.
let server;
if(process.argv[2]) {
  const official=await build({entryPoints:[resolve(process.argv[2])],bundle:true,write:false,format:'cjs',platform:'node',nodePaths:[resolve('node_modules')]});
  const context={exports:{},module:{exports:{}},require:createRequire(import.meta.url)};context.exports=context.module.exports;
  vm.runInNewContext(official.outputFiles[0].text,context);server=context.module.exports;
}
const source='proxies:\n  - name: "香港😀"\n    type: ss\n    password: fixture\nproxy-groups:\n  - name: Manual\n    type: select\n    proxies: [DIRECT]\nrules: ["MATCH,Manual"]\n';
const before=JSON.parse(dispatch(JSON.stringify({command:'parse',source})));
assert(before.ok);if(server)assert.equal(before.revision,server.openDocument(source).revision);
const data=structuredClone(before.data);data['proxy-groups'].push({name:'New',type:'url-test','include-all-proxies':true,url:'https://example.com/204',interval:300});
const result=JSON.parse(dispatch(JSON.stringify({command:'patch',source,data})));
assert.equal(result.patch.operations.length,1);
if(server) {
  const applied=server.applyPatch(source,result.patch);
  assert.equal(applied.conflicts.length,0);
  assert.equal(JSON.stringify(applied.document.data),JSON.stringify(data));
  assert.equal(applied.document.data.proxies[0].password,'fixture');
  assert.equal(server.applyPatch(source.replace('name: Manual','name: Changed'),result.patch).conflicts.length,1);
}
assert.equal(JSON.parse(dispatch(JSON.stringify({command:'parse',source:'a: 1\na: 2'}))).ok,false);
assert.equal(JSON.parse(dispatch(JSON.stringify({command:'parse',source:'a: &a [*a]'}))).ok,false);
const sandbox={};vm.runInNewContext(readFileSync('../../Hako/Resources/mihomo-config-engine.js','utf8'),sandbox);
assert.deepEqual(JSON.parse(sandbox.HakoMihomoConfig.dispatch(JSON.stringify({command:'parse',source}))),before);
console.log('YAML engine: packaged bundle, Unicode hashes, preserved fields, duplicate keys and cyclic aliases passed'+(server?'; independent official patch application and conflict checks passed':''));
