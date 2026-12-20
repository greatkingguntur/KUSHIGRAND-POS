import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
import {workspaceRolesForRole} from '../js/auth-policy.js';

function access(){
  const storage=()=>{const map=new Map();return {
    getItem:k=>map.get(k), setItem:(k,v)=>map.set(k,v), removeItem:k=>map.delete(k)
  }};
  const window={};
  runInNewContext(readFileSync(new URL('../../../BalajiProduct/workspace-access.js',import.meta.url),'utf8'),
    {window,localStorage:storage(),sessionStorage:storage()});
  return window.FuntastikAccess;
}
const a={restaurant_id:'a'}, b={restaurant_id:'b'};
test('multiple outlets always require a valid explicit selection',()=>{
  const x=access();
  assert.equal(x.selected('staff',[a,b]),null);
  x.remember('staff','b');
  assert.equal(x.selected('staff',[a,b]),b);
  assert.equal(x.selected('other',[a,b]),null);
  assert.equal(x.selected('staff',[a,{restaurant_id:'c'}]),null);
  assert.equal(x.selected('staff',[a,b]),null);
});
test('legacy waiter permissions equal server permissions',()=>{
  assert.equal(access().normalize(' WAITER '),'server');
  assert.deepEqual(workspaceRolesForRole('waiter'),['waiter']);
});
test('unverified staff cannot open a restaurant',async()=>{
  await assert.rejects(access().enter({}, {id:'u'},[a]), /Verify/);
});
