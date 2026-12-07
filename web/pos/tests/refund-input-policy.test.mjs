import test from "node:test";
import assert from "node:assert/strict";
import { parseRefundAmount, normalizeRefundReason } from "../js/refund-input-policy.js";
test("parses rupee amounts precisely to paise",()=>{assert.deepEqual(parseRefundAmount("10",2500),{valid:true,amountPaise:1000});assert.deepEqual(parseRefundAmount("10.5",2500),{valid:true,amountPaise:1050});assert.deepEqual(parseRefundAmount("10.05",2500),{valid:true,amountPaise:1005});});
test("rejects amounts above the remaining balance and malformed precision",()=>{for(const value of ["25.01","0","-1","1.001","1,000","abc",""])assert.equal(parseRefundAmount(value,2500).valid,false);assert.equal(parseRefundAmount("1",0).valid,false);});
test("trims refund reasons and rejects cancelled, blank or oversized input",()=>{assert.deepEqual(normalizeRefundReason("  Customer request  "),{valid:true,reason:"Customer request"});assert.equal(normalizeRefundReason("").valid,false);assert.equal(normalizeRefundReason(null).valid,false);assert.equal(normalizeRefundReason("x".repeat(501)).valid,false);});
