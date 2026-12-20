import test from "node:test";
import assert from "node:assert/strict";
import { canAccessWorkspace, canTransitionOrder, formatPaise, normalizeOrderStatus, normalizeRole, ORDER_STATUSES } from "../js/shared-business-rules.js";

test("role aliases and workspace access are consistent",()=>{
 assert.equal(normalizeRole(" Waiter "),"server");
 assert.equal(canAccessWorkspace("owner","hotel"),false);
 assert.equal(canAccessWorkspace("manager","delivery"),false);
 assert.equal(canAccessWorkspace("cashier","hotel"),false);
 assert.equal(canAccessWorkspace("kitchen","billing"),false);
});
test("order lifecycle normalizes aliases and permits only declared transitions",()=>{
 assert.deepEqual(ORDER_STATUSES,["draft","confirmed","kitchen","preparing","ready","served","billed","paid","closed","cancelled"]);
 assert.equal(normalizeOrderStatus("in progress"),"preparing");
 assert.equal(normalizeOrderStatus("unknown"),null);
 assert.equal(canTransitionOrder("draft","confirmed"),true);
 assert.equal(canTransitionOrder("draft","paid"),false);
 assert.equal(canTransitionOrder("paid","closed"),true);
 assert.equal(canTransitionOrder("closed","preparing"),false);
});
test("currency formatting accepts paise only",()=>{
 assert.equal(formatPaise(12345),"₹123.45");
 assert.throws(()=>formatPaise(12.5),/safe integer/);
});
