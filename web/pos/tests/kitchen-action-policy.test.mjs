import test from "node:test";
import assert from "node:assert/strict";
import { beginKitchenItemUpdate } from "../js/kitchen-action-policy.js";
test("blocks duplicate concurrent status updates for the same item",()=>{const pending=new Set();assert.equal(beginKitchenItemUpdate(pending,"item-1"),true);assert.equal(beginKitchenItemUpdate(pending,"item-1"),false);pending.delete("item-1");assert.equal(beginKitchenItemUpdate(pending,"item-1"),true);});
test("does not lock invalid item identifiers",()=>{assert.equal(beginKitchenItemUpdate(new Set(),""),false);});
