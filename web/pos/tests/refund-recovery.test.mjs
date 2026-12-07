import test from "node:test";
import assert from "node:assert/strict";
import { readPendingRefund, savePendingRefund, clearPendingRefund } from "../js/refund-recovery.js";
function storage(){const values=new Map();return {setItem:(k,v)=>values.set(k,v),getItem:k=>values.get(k)||null,removeItem:k=>values.delete(k)};}
const pending={paymentTransactionId:"payment-1",idempotencyKey:"webpos-12345678-1234-1234-1234-123456789abc",amountPaise:1000,reason:"Customer refund"};
test("pending refund retains the same idempotency key for safe retries",()=>{const s=storage();savePendingRefund(s,"refund",pending);assert.deepEqual(readPendingRefund(s,"refund","payment-1"),pending);assert.deepEqual(readPendingRefund(s,"refund","payment-1"),pending);});
test("malformed pending refund state is cleared",()=>{const s=storage();s.setItem("refund","{");assert.equal(readPendingRefund(s,"refund","payment-1"),null);assert.equal(s.getItem("refund"),null);s.setItem("refund",JSON.stringify({...pending,amountPaise:0}));assert.equal(readPendingRefund(s,"refund","payment-1"),null);});
test("successful reconciliation clears the pending refund key",()=>{const s=storage();savePendingRefund(s,"refund",pending);clearPendingRefund(s,"refund");assert.equal(s.getItem("refund"),null);});
test("does not restore a pending refund under a different payment",()=>{const s=storage();savePendingRefund(s,"refund",pending);assert.equal(readPendingRefund(s,"refund","payment-2"),null);assert.equal(s.getItem("refund"),null);});
test("trims refund reason and payment identifier before persistence",()=>{const s=storage();savePendingRefund(s,"refund",{...pending,paymentTransactionId:" payment-1 ",reason:"  Customer refund  "});assert.deepEqual(readPendingRefund(s,"refund","payment-1"),pending);});
test("rejects non-text, blank or oversized refund reasons",()=>{const s=storage();for(const reason of ["   ",42,"x".repeat(501)])assert.throws(()=>savePendingRefund(s,"refund",{...pending,reason}));assert.equal(s.getItem("refund"),null);});
