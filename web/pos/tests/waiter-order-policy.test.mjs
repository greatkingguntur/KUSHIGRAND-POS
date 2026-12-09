import test from "node:test";
import assert from "node:assert/strict";
import { validateGuestCount, validateOrderQuantity } from "../js/waiter-order-policy.js";
test("accepts whole-number guest counts and quantities within bounds",()=>{for(const n of [1,2,100]){assert.equal(validateGuestCount(n),"");assert.equal(validateOrderQuantity(n),"");}});
test("rejects fractional, zero, negative and oversized guest counts",()=>{for(const n of [0,-1,1.5,101,NaN,Infinity])assert.notEqual(validateGuestCount(n),"");});
test("rejects fractional, zero, negative and oversized order quantities",()=>{for(const n of [0,-1,1.5,101,NaN,Infinity])assert.notEqual(validateOrderQuantity(n),"");});
