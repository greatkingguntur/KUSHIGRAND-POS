import test from "node:test";
import assert from "node:assert/strict";
import { readPendingCheckout, savePendingCheckout, clearPendingCheckout } from "../js/payment-recovery.js";
const pending={checkoutKey:"webpos-12345678-1234-1234-1234-123456789abc",orderId:"order-1",onlineAmount:3000,method:"upi",payments:[{method:"cash",amount_paise:2000},{method:"upi",amount_paise:3000}],discountPaise:0,taxMode:"none",taxRate:0};
function storage(){const values=new Map();return {setItem:(k,v)=>values.set(k,v),getItem:k=>values.get(k)||null,removeItem:k=>values.delete(k)};}
test("stores and reads a valid pending payment for its restaurant",()=>{const s=storage();savePendingCheckout(s,"p",pending);assert.deepEqual(readPendingCheckout(s,"p","restaurant-1"),pending);});
test("clears malformed or mismatched pending payment state",()=>{const s=storage();s.setItem("p","{");assert.equal(readPendingCheckout(s,"p","r1"),null);s.setItem("p",JSON.stringify({...pending,restaurantId:"another"}));assert.equal(readPendingCheckout(s,"p","r1"),null);assert.equal(s.getItem("p"),null);});
test("rejects pending records whose online total or method is inconsistent",()=>{const s=storage();s.setItem("p",JSON.stringify({...pending,onlineAmount:4000}));assert.equal(readPendingCheckout(s,"p","r1"),null);s.setItem("p",JSON.stringify({...pending,payments:[{method:"upi",amount_paise:100},{method:"card",amount_paise:200}]}));assert.equal(readPendingCheckout(s,"p","r1"),null);});
test("clears a successfully reconciled pending payment",()=>{const s=storage();savePendingCheckout(s,"p",pending);clearPendingCheckout(s,"p");assert.equal(s.getItem("p"),null);});
