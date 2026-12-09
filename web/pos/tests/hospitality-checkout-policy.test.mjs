import test from "node:test";
import assert from "node:assert/strict";
import {buildSplitPayments,validateDiscount,calculateSettlement} from "../js/hospitality-checkout-policy.js";
const key=n=>`00000000-0000-4000-8000-${String(n).padStart(12,"0")}`;
test("builds supported split tender entries with stable idempotency keys",()=>{
 const payments=buildSplitPayments([{amountPaise:5000,method:"cash",idempotencyKey:key(1)},{amountPaise:2500,method:"upi",idempotencyKey:key(2),reference:"UPI-42"}]);
 assert.deepEqual(payments.map(x=>x.amount_paise),[5000,2500]);assert.equal(payments[1].reference,"UPI-42");
});
test("rejects invalid, duplicate and excessive split tender entries",()=>{
 for(const rows of [[],Array.from({length:5},(_,i)=>({amountPaise:1,method:"cash",idempotencyKey:key(i+1)})),[{amountPaise:0,method:"cash",idempotencyKey:key(1)}],[{amountPaise:1,method:"wallet",idempotencyKey:key(1)}],[{amountPaise:1,method:"cash",idempotencyKey:key(1)},{amountPaise:2,method:"cash",idempotencyKey:key(1)}],[{amountPaise:1,method:"cash",idempotencyKey:"bad"}]])assert.throws(()=>buildSplitPayments(rows));
});
test("discount requires a meaningful reason and whole paise",()=>{
 assert.deepEqual(validateDiscount(1000,"Manager approved"),{amountPaise:1000,reason:"Manager approved"});
 assert.deepEqual(validateDiscount(0,""),{amountPaise:0,reason:null});
 assert.throws(()=>validateDiscount(1,""));assert.throws(()=>validateDiscount(1.2,"Valid reason"));
});
test("calculates partial and full settlement and blocks overpayment",()=>{
 const split=buildSplitPayments([{amountPaise:3000,method:"cash",idempotencyKey:key(1)},{amountPaise:2000,method:"card",idempotencyKey:key(2)}]);
 assert.deepEqual(calculateSettlement(10000,0,split),{paidPaise:5000,balancePaise:5000,settled:false});
 assert.deepEqual(calculateSettlement(10000,5000,[{amount_paise:5000}]),{paidPaise:10000,balancePaise:0,settled:true});
 assert.throws(()=>calculateSettlement(10000,9000,[{amount_paise:1001}]));
});
