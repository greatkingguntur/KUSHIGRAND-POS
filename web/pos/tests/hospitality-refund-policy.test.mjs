import test from "node:test";
import assert from "node:assert/strict";
import {validateHospitalityRefundRequest,canReviewHospitalityRefund,canCompleteHospitalityRefund} from "../js/hospitality-refund-policy.js";
test("validates positive whole-paise refund requests and meaningful reasons",()=>{
 assert.deepEqual(validateHospitalityRefundRequest(1250,"Guest cancellation"),{amountPaise:1250,reason:"Guest cancellation"});
 for(const [amount,reason] of [[0,"Valid reason"],[-1,"Valid reason"],[1.2,"Valid reason"],[10,""],[10,"ok"],[10,"x".repeat(241)]])assert.throws(()=>validateHospitalityRefundRequest(amount,reason));
});
test("only owners and managers can review pending refunds",()=>{
 assert.equal(canReviewHospitalityRefund("owner","requested"),true);
 assert.equal(canReviewHospitalityRefund("manager","requested"),true);
 assert.equal(canReviewHospitalityRefund("server","requested"),false);
 assert.equal(canReviewHospitalityRefund("manager","approved"),false);
});
test("only owners and managers can complete approved refunds",()=>{
 assert.equal(canCompleteHospitalityRefund("owner","approved"),true);
 assert.equal(canCompleteHospitalityRefund("server","approved"),false);
 assert.equal(canCompleteHospitalityRefund("manager","requested"),false);
});
