const {test}=require('node:test');
const assert=require('node:assert/strict');
const {History,valid}=require('../internal/server/web/workshop-image-markup.js');
const red={color:'#f04452',width:.02,points:[[.1,.2],[.8,.9]]};
test('image mark undo/redo, reopening and isolated cancelled edits',()=>{
 const history=new History([red]);assert.equal(history.dirty,false);
 history.undo();assert.equal(history.dirty,true);assert.equal(history.canRedo,true);
 history.redo();assert.equal(history.dirty,false);assert.deepEqual(history.snapshot(),[red]);
 history.undo();history.append({color:'#3885ef',width:.01,points:[[.2,.4]]});
 assert.equal(history.canRedo,false);assert.equal(history.dirty,true);
 const saved=history.snapshot(),reopened=new History(saved);reopened.undo();
 assert.equal(saved.length,1);assert.equal(history.snapshot().length,1);assert.equal(reopened.snapshot().length,0);
 saved[0].points[0][0]=.9;assert.notEqual(history.snapshot()[0].points[0][0],.9);
});
test('annotation bounds reject invalid geometry and preserve the previous edit',()=>{
 const history=new History([red]);
 for(const stroke of [{...red,points:[]},{...red,width:NaN},{...red,width:0},{...red,color:'url(invalid)'},{...red,points:[[2,0]]},{...red,points:[[0,Infinity]]}]){
  assert.equal(valid([stroke]),false);assert.throws(()=>history.append(stroke));assert.deepEqual(history.snapshot(),[red]);
 }
 assert.equal(valid(Array(1001).fill(red)),false);
 assert.equal(valid([{...red,points:Array(100001).fill([0,0])}]),false);
});
