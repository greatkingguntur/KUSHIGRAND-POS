import test from "node:test";
import assert from "node:assert/strict";
import {assertTenantContext,assertNoCrossTenantRecord,assertVenuePaymentMode} from "../js/hospitality-integration-contract-policy.js";
import {assertTenantReportDatasets} from "../js/restaurant-reporting-integration-policy.js";
import {hasHospitalityPermission} from "../js/hospitality-permissions-policy.js";
import {buildSplitPayments,calculateSettlement} from "../js/hospitality-checkout-policy.js";
import {allocateFolioPayment,validateVenuePaymentMode} from "../js/hospitality-folio-settlement-policy.js";
import {summarizeDaily,previousRange,validateRange} from "../../../BalajiProduct/reports-core.mjs";

const context={restaurantId:"restaurant-a",userId:"user-owner"};
const from="2026-12-01",to="2026-12-02";
const id=n=>"00000000-0000-4000-8000-"+String(n).padStart(12,"0");

test("release path preserves one authenticated restaurant boundary across reports and hospitality",()=>{
 const tenant=assertTenantContext(context);
 const reports={daily:[{restaurant_id:tenant.restaurantId,sales_date:from,paid_orders:2,collected_paise:12500}],payments:[{restaurant_id:tenant.restaurantId,sales_date:to,payment_method:"upi"}]};
 assert.equal(assertTenantReportDatasets(tenant.restaurantId,from,to,reports),true);
 assert.equal(assertNoCrossTenantRecord(tenant,{restaurant_id:tenant.restaurantId}),true);
});

test("release path blocks cross-tenant report rows and hospitality records",()=>{
 const tenant=assertTenantContext(context);
 assert.throws(()=>assertTenantReportDatasets(tenant.restaurantId,from,to,{daily:[{restaurant_id:"restaurant-b",sales_date:from}]}),/tenant mismatch/);
 assert.throws(()=>assertNoCrossTenantRecord(tenant,{restaurant_id:"restaurant-b"}),/Cross-tenant/);
});

test("role matrix keeps owner, receptionist, waiter and kitchen responsibilities separated",()=>{
 assert.equal(hasHospitalityPermission("owner","reports:read"),true);
 assert.equal(hasHospitalityPermission("receptionist","reservations:write"),true);
 assert.equal(hasHospitalityPermission("waiter","room_service:write"),true);
 assert.equal(hasHospitalityPermission("waiter","folio:write"),false);
 assert.equal(hasHospitalityPermission("kitchen","kitchen:write"),true);
 assert.equal(hasHospitalityPermission("kitchen","reports:read"),false);
 assert.equal(hasHospitalityPermission("unknown","rooms:read"),false);
});

test("venue payments reconcile split checkout and folio balances in whole paise",()=>{
 const tenders=buildSplitPayments([
  {amountPaise:3000,method:"cash",idempotencyKey:id(1)},
  {amountPaise:2500,method:"upi",idempotencyKey:id(2)},
  {amountPaise:1500,method:"card",idempotencyKey:id(3)}
 ]);
 assert.deepEqual(calculateSettlement(10000,1000,tenders),{paidPaise:8000,balancePaise:2000,settled:false});
 assert.deepEqual(allocateFolioPayment(2000,2000),{paidPaise:2000,balancePaise:0,settled:true});
 for(const method of ["cash","upi","card"]){
  assert.equal(assertVenuePaymentMode(method),method);
  assert.equal(validateVenuePaymentMode(method),method);
 }
});

test("release path rejects online gateway payment modes and over-settlement",()=>{
 assert.throws(()=>assertVenuePaymentMode("razorpay"));
 assert.throws(()=>validateVenuePaymentMode("website"));
 assert.throws(()=>calculateSettlement(5000,4500,[{amount_paise:501}]),/exceed/);
 assert.throws(()=>allocateFolioPayment(1000,1001));
});

test("report dates remain inclusive and previous periods are adjacent and equal length",()=>{
 assert.deepEqual(validateRange(from,to),{from,to,days:2});
 assert.deepEqual(previousRange(from,to),{from:"2026-11-29",to:"2026-11-30",days:2});
 assert.equal(assertTenantReportDatasets(context.restaurantId,from,to,{daily:[{restaurant_id:context.restaurantId,sales_date:to}]}),true);
 assert.throws(()=>assertTenantReportDatasets(context.restaurantId,from,to,{daily:[{restaurant_id:context.restaurantId,sales_date:"2026-12-03"}]}),/outside selected range/);
});

test("paid-sales report totals stay aligned with whole-paise settlement records",()=>{
 const daily=[{paid_orders:2,collected_paise:12500},{paid_orders:1,collected_paise:7500}];
 assert.deepEqual(summarizeDaily(daily),{days:2,orders:3,collectedPaise:20000});
 const tenders=buildSplitPayments([{amountPaise:12500,method:"upi",idempotencyKey:id(4)},{amountPaise:7500,method:"cash",idempotencyKey:id(5)}]);
 assert.equal(tenders.reduce((sum,row)=>sum+row.amount_paise,0),summarizeDaily(daily).collectedPaise);
});
