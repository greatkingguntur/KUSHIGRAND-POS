import test from "node:test";
import assert from "node:assert/strict";
import { analyzePaymentBreakdown, nextPaymentMethod } from "../js/payment-policy.js";

test("accepts exact cash-only and mixed cash, UPI QR and card terminal tenders",()=>{
 assert.equal(analyzePaymentBreakdown([{method:"cash",amount_paise:5000}],5000).valid,true);
 const result=analyzePaymentBreakdown([{method:"cash",amount_paise:2000},{method:"upi",amount_paise:3000}],5000);
 assert.equal(result.valid,true);
 assert.equal(result.totalPaise,5000);
 assert.equal(result.onlinePayment,null);
 assert.equal(analyzePaymentBreakdown([{method:"card",amount_paise:5000}],5000).valid,true);
});
test("rejects mismatched totals, unsupported methods and invalid amounts",()=>{
 assert.equal(analyzePaymentBreakdown([{method:"cash",amount_paise:100}],101).valid,false);
 assert.equal(analyzePaymentBreakdown([{method:"bitcoin",amount_paise:100}],100).valid,false);
 assert.equal(analyzePaymentBreakdown([{method:"cash",amount_paise:0}],0).valid,false);
 assert.equal(analyzePaymentBreakdown([{method:"upi",amount_paise:99}],99).valid,true);
});
test("supports mixed payment modes without a provider or gateway constraint",()=>{
 const result=analyzePaymentBreakdown([{method:"upi",amount_paise:1500},{method:"card",amount_paise:2500},{method:"cash",amount_paise:500}],4500);
 assert.equal(result.valid,true);
 assert.equal(result.totalPaise,4500);
});
test("supports at most ten accepted tender rows",()=>{
 assert.equal(analyzePaymentBreakdown(Array.from({length:11},()=>({method:"cash",amount_paise:100})),1100).valid,false);
});
test("suggests another local payment method without invoking a gateway",()=>{
 assert.equal(nextPaymentMethod([]),"upi");
 assert.equal(nextPaymentMethod([{method:"cash"}]),"upi");
 assert.equal(nextPaymentMethod([{method:"upi"}]),"cash");
 assert.equal(nextPaymentMethod([{method:"card"},{method:"cash"}]),"cash");
});
