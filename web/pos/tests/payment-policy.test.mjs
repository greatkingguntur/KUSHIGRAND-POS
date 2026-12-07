import test from "node:test";
import assert from "node:assert/strict";
import { analyzePaymentBreakdown, nextPaymentMethod, requiresGatewayCheckout } from "../js/payment-policy.js";
test("accepts exact cash-only and mixed cash plus one gateway payment",()=>{
 assert.equal(analyzePaymentBreakdown([{method:"cash",amount_paise:5000}],5000).valid,true);
 const result=analyzePaymentBreakdown([{method:"cash",amount_paise:2000},{method:"upi",amount_paise:3000}],5000);
 assert.equal(result.valid,true);assert.equal(result.onlinePayment.method,"upi");
});
test("rejects mismatch, invalid methods, unsafe amounts and multiple gateway methods",()=>{
 assert.equal(analyzePaymentBreakdown([{method:"cash",amount_paise:100}],101).valid,false);
 assert.equal(analyzePaymentBreakdown([{method:"bitcoin",amount_paise:100}],100).valid,false);
 assert.equal(analyzePaymentBreakdown([{method:"cash",amount_paise:0}],0).valid,false);
 assert.equal(analyzePaymentBreakdown([{method:"upi",amount_paise:100},{method:"card",amount_paise:100}],200).valid,false);
 assert.equal(analyzePaymentBreakdown([{method:"upi",amount_paise:99}],99).valid,false);
});
test("supports at most ten payment rows",()=>{
 assert.equal(analyzePaymentBreakdown(Array.from({length:11},()=>({method:"cash",amount_paise:100})),1100).valid,false);
});

test("chooses an online tender after offline methods, then cash after one gateway method",()=>{
 assert.equal(nextPaymentMethod([]),"upi");assert.equal(nextPaymentMethod([{method:"cash"}]),"upi");assert.equal(nextPaymentMethod([{method:"other"}]),"upi");assert.equal(nextPaymentMethod([{method:"upi"}]),"cash");assert.equal(nextPaymentMethod([{method:"card"},{method:"cash"}]),"cash");
});

test("only UPI and card tenders require Razorpay checkout",()=>{assert.equal(requiresGatewayCheckout([{method:"cash"}]),false);assert.equal(requiresGatewayCheckout([{method:"other"}]),false);assert.equal(requiresGatewayCheckout([{method:"upi"}]),true);assert.equal(requiresGatewayCheckout([{method:"card"},{method:"cash"}]),true);});
