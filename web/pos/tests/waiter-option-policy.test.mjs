import test from "node:test";
import assert from "node:assert/strict";
import { validateOptionSelection } from "../js/waiter-option-policy.js";
test("optional groups may be left unselected",()=>{assert.equal(validateOptionSelection({min_selections:0,max_selections:1,is_required:false},0),"");});
test("required groups require at least one selection",()=>{assert.match(validateOptionSelection({min_selections:0,max_selections:1,is_required:true},0),/Select 1 to 1/);});
test("selection limits are enforced",()=>{assert.equal(validateOptionSelection({min_selections:1,max_selections:2},1),"");assert.match(validateOptionSelection({min_selections:1,max_selections:2},3),/Select 1 to 2/);});
