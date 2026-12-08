// YAML syntax only. Native Swift owns group editing and all network operations.
import { parseDocument, stringify } from 'yaml';

function canonical(v) {
  if (v === undefined) return 'undefined';
  if (Array.isArray(v)) return '[' + v.map(canonical).join(',') + ']';
  if (v !== null && typeof v === 'object') return '{' + Object.keys(v).sort().map(k => JSON.stringify(k) + ':' + canonical(v[k])).join(',') + '}';
  return JSON.stringify(v);
}
// MetaCubeXD config-editor's public FNV-1a concurrency protocol (UTF-16 units).
function hash(v) {
  const text=canonical(v); let value=2166136261;
  for(let i=0;i<text.length;i++) value=Math.imul(value^text.charCodeAt(i),0x01000193);
  return (value>>>0).toString(16).padStart(8,'0');
}
function parse(text) {
  const doc=parseDocument(text,{uniqueKeys:true});
  if(doc.errors.length) throw Error('invalid-yaml');
  const data=doc.toJS({maxAliasCount:100});
  if(!data || Array.isArray(data) || typeof data!=='object') throw Error('invalid-root');
  return data;
}
export function dispatch(input) {
  try {
    const args=JSON.parse(input);
    if(args.command==='section') {
      const source=args.source.trim()?args.source:'{}';
      parse(source);
      if(!['listeners'].includes(args.key)||!Array.isArray(args.value)) throw Error('invalid-section');
      const doc=parseDocument(source,{uniqueKeys:true});doc.set(args.key,JSON.parse(canonical(args.value)));
      return JSON.stringify({ok:true,source:doc.toString()});
    }
    if(args.command==='format') return JSON.stringify({ok:true,source:stringify(JSON.parse(canonical(args.data)),{lineWidth:0})});
    const before=parse(args.source);
    if(args.command==='parse') return JSON.stringify({ok:true,data:before,revision:hash(before)});
    if(args.command!=='patch') throw Error('invalid-command');
    const after=args.data;
    const operations=[];
    for(const key of new Set([...Object.keys(before),...Object.keys(after)])) {
      if(canonical(before[key])===canonical(after[key])) continue;
      if(['__proto__','prototype','constructor'].includes(key)) throw Error('invalid-key');
      const op={op:Object.hasOwn(after,key)?'set':'remove',target:{path:[key]},expectedHash:hash(before[key])};
      if(op.op==='set') op.value=after[key];
      operations.push(op);
    }
    return JSON.stringify({ok:true,patch:{version:1,baseRevision:hash(before),operations}});
  } catch { return JSON.stringify({ok:false}); }
}
