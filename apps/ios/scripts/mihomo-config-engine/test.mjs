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
// Listener CRUD must patch only listeners and preserve secrets/unmodeled fields elsewhere.
const listenerSource=source+'authentication: ["global:fixture"]\nlisteners:\n  - name: local\n    type: socks\n    listen: 127.0.0.1\n    port: 7891\n    users: []\n    inbound-tfo: true\n';
const listenerData=JSON.parse(dispatch(JSON.stringify({command:'parse',source:listenerSource}))).data;
const candidates=[];
const added=structuredClone(listenerData);
added.listeners.push({name:'secure',type:'trojan',listen:'127.0.0.1',port:8443,'allow-insecure':true,users:[{username:'phone',password:'fixture-trojan'}]});candidates.push(added);
const edited=structuredClone(listenerData);edited.listeners[0].port=7892;candidates.push(edited);
const deleted=structuredClone(listenerData);deleted.listeners=[];candidates.push(deleted);
for(const candidate of candidates) {
  const input=JSON.stringify({command:'patch',source:listenerSource,data:candidate});
  const result=JSON.parse(dispatch(input));
  assert.equal(result.ok,true);assert.equal(result.patch.operations.length,1);
  assert.deepEqual(result.patch.operations[0].target.path,['listeners']);
  assert(result.patch.operations[0].expectedHash);
  assert.deepEqual(JSON.parse(sandbox.HakoMihomoConfig.dispatch(input)),result);
  if(server) {
    const applied=server.applyPatch(listenerSource,result.patch);assert.equal(applied.conflicts.length,0);
    assert.deepEqual(JSON.parse(JSON.stringify(applied.document.data)),candidate);
  }
}
console.log('Listener YAML: add/edit/delete patches, packaged engine parity and unrelated configuration preservation passed');
const sectionSource='# preserved comment\ndns:\n  enable: true\nlisteners: []\n';
const sectionInput=JSON.stringify({command:'section',source:sectionSource,key:'listeners',value:added.listeners});
const section=JSON.parse(dispatch(sectionInput));assert.equal(section.ok,true);
assert(section.source.includes('# preserved comment'));
assert.deepEqual(JSON.parse(dispatch(JSON.stringify({command:'parse',source:section.source}))).data,{dns:{enable:true},listeners:added.listeners});
assert.deepEqual(JSON.parse(sandbox.HakoMihomoConfig.dispatch(sectionInput)),section);
// Swift dictionaries may encode identical objects in a different key order on
// each call. Preview and apply must produce byte-identical files in that case.
const reverseKeys=value=>Array.isArray(value)?value.map(reverseKeys):value&&typeof value==='object'?Object.fromEntries(Object.entries(value).reverse().map(([key,item])=>[key,reverseKeys(item)])):value;
for(const input of [
  {command:'section',source:sectionSource,key:'listeners',value:added.listeners}
]) {
  const first=JSON.parse(dispatch(JSON.stringify(input)));
  const reordered=JSON.parse(dispatch(JSON.stringify(reverseKeys(input))));
  assert.deepEqual(reordered,first,'YAML writes must be stable across dictionary order');
  assert.deepEqual(JSON.parse(sandbox.HakoMihomoConfig.dispatch(JSON.stringify(reverseKeys(input)))),first);
}
const formatted=JSON.parse(dispatch(JSON.stringify({command:'format',data:{z:1,a:{z:2,a:3}}})));
assert.equal(formatted.ok,true);assert(formatted.source.startsWith('a:\n  a: 3\n  z: 2\nz: 1'));
assert.deepEqual(JSON.parse(sandbox.HakoMihomoConfig.dispatch(JSON.stringify({command:'format',data:{z:1,a:{z:2,a:3}}}))),formatted);
console.log('YAML engine: packaged bundle, Unicode hashes, preserved fields, duplicate keys and cyclic aliases passed'+(server?'; independent official patch application and conflict checks passed':''));
