import test from "node:test";
import assert from "node:assert/strict";
import { readPendingCheckout, savePendingCheckout, clearPendingCheckout } from "../js/payment-recovery.js";
const pending={restaurantId:"restaurant-1",checkoutKey:"webpos-12345678-1234-1234-1234-123456789abc",orderId:"order-1",onlineAmount:3000,method:"upi",payments:[{method:"cash",amount_paise:2000},{method:"upi",amount_paise:3000}],discountPaise:0,taxMode:"none",taxRate:0};
function storage(){const values=new Map();return {setItem:(k,v)=>values.set(k,v),getItem:k=>values.get(k)||null,removeItem:k=>values.delete(k)};}
test("stores and reads a valid pending payment for its restaurant",()=>{const s=storage();savePendingCheckout(s,"p",pending);const restored=readPendingCheckout(s,"p","restaurant-1");const {createdAt,totalPaise,...record}=restored;assert.deepEqual(record,pending);assert.equal(totalPaise,5000);assert.ok(Number.isSafeInteger(createdAt));});
test("clears malformed or mismatched pending payment state",()=>{const s=storage();s.setItem("p","{");assert.equal(readPendingCheckout(s,"p","restaurant-1"),null);s.setItem("p",JSON.stringify({...pending,restaurantId:"another"}));assert.equal(readPendingCheckout(s,"p","restaurant-1"),null);assert.equal(s.getItem("p"),null);});
test("rejects pending records whose online total or method is inconsistent",()=>{const s=storage();s.setItem("p",JSON.stringify({...pending,onlineAmount:4000}));assert.equal(readPendingCheckout(s,"p","restaurant-1"),null);s.setItem("p",JSON.stringify({...pending,payments:[{method:"upi",amount_paise:100},{method:"card",amount_paise:200}]}));assert.equal(readPendingCheckout(s,"p","restaurant-1"),null);});
test("clears a successfully reconciled pending payment",()=>{const s=storage();savePendingCheckout(s,"p",pending);clearPendingCheckout(s,"p");assert.equal(s.getItem("p"),null);});
test("stamps pending records and expires stale or future-dated recovery state",()=>{const s=storage();savePendingCheckout(s,"p",pending);const saved=JSON.parse(s.getItem("p"));assert.ok(Number.isSafeInteger(saved.createdAt));s.setItem("p",JSON.stringify({...saved,createdAt:Date.now()-24*60*60*1000-1}));assert.equal(readPendingCheckout(s,"p","restaurant-1"),null);assert.equal(s.getItem("p"),null);s.setItem("p",JSON.stringify({...pending,createdAt:Date.now()+10*60*1000}));assert.equal(readPendingCheckout(s,"p","restaurant-1"),null);});

test("stores and verifies the exact total of all tender rows",()=>{
 const s=storage();savePendingCheckout(s,"p",pending);
 assert.equal(JSON.parse(s.getItem("p")).totalPaise,5000);
 const tampered={...JSON.parse(s.getItem("p")),totalPaise:6000};
 s.setItem("p",JSON.stringify(tampered));
 assert.equal(readPendingCheckout(s,"p","restaurant-1"),null);
 assert.equal(s.getItem("p"),null);
});
test("does not persist a pending checkout whose supplied total disagrees with tenders",()=>{
 const s=storage();assert.throws(()=>savePendingCheckout(s,"p",{...pending,totalPaise:7000}));
 assert.equal(s.getItem("p"),null);
});
