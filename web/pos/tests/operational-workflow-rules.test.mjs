import test from "node:test";
import assert from "node:assert/strict";
import {SERVICE_MODES,KITCHEN_TRANSITIONS,ROOM_TRANSITIONS,transitionAllowed,validateOrderCommand,validateTableAllocationChange,routeKitchenTicket,reconcileInventory,calculateEventBalance,assertTenantScope,normalizeOperationalAuditEvent} from "../js/operational-workflow-rules.js";

test("restaurant order modes and required dine-in table are enforced",()=>{
 assert.deepEqual(SERVICE_MODES,["dine_in","takeaway","delivery"]);
 assert.equal(validateOrderCommand({restaurantId:"r1",orderId:"o1",serviceMode:"takeaway",items:[{itemId:"i1",quantity:2,unitPricePaise:1250}]}),true);
 assert.throws(()=>validateOrderCommand({restaurantId:"r1",orderId:"o1",serviceMode:"dine_in",items:[{itemId:"i1",quantity:1,unitPricePaise:10}]}),/table/);
 assert.throws(()=>validateOrderCommand({restaurantId:"r1",orderId:"o1",serviceMode:"delivery",items:[{itemId:"i1",quantity:1.5,unitPricePaise:10}]}),/whole quantity/);
});
test("table merge, split and transfer commands reject ambiguous allocations",()=>{
 assert.equal(validateTableAllocationChange({restaurantId:"r1",sourceTableIds:["t1","t2"],targetTableId:"t3"}).sourceTableIds.length,2);
 assert.throws(()=>validateTableAllocationChange({restaurantId:"r1",sourceTableIds:["t1"],targetTableId:"t1"}),/cannot also/);
 assert.throws(()=>validateTableAllocationChange({restaurantId:"r1",sourceTableIds:["t1","t1"],targetTableId:"t2"}),/unique/);
});
test("kitchen routing requires configured station for each ticket item",()=>{
 const stations=[{stationId:"grill"},{stationId:"bar"}];
 assert.deepEqual(routeKitchenTicket({restaurantId:"r1",ticketId:"k1",items:[{itemId:"i1",stationId:"grill",quantity:1}]},stations),[{itemId:"i1",stationId:"grill",quantity:1}]);
 assert.throws(()=>routeKitchenTicket({restaurantId:"r1",ticketId:"k1",items:[{itemId:"i1",stationId:"unknown"}]},stations),/configured station/);
 assert.equal(transitionAllowed(KITCHEN_TRANSITIONS,"preparing","ready"),true);
 assert.equal(transitionAllowed(KITCHEN_TRANSITIONS,"served","preparing"),false);
});
test("hotel room lifecycle prevents invalid state jumps",()=>{
 assert.equal(transitionAllowed(ROOM_TRANSITIONS,"available","reserved"),true);
 assert.equal(transitionAllowed(ROOM_TRANSITIONS,"occupied","cleaning"),false);
 assert.equal(transitionAllowed(ROOM_TRANSITIONS,"checkout_pending","cleaning"),true);
});
test("inventory reconciliation exposes variance and supports wastage",()=>{
 assert.deepEqual(reconcileInventory({openingQuantity:100,receivedQuantity:30,soldQuantity:45,wastageQuantity:5,adjustmentQuantity:0,closingQuantity:80}),{expectedClosingQuantity:80,actualClosingQuantity:80,variance:0,balanced:true});
 assert.equal(reconcileInventory({openingQuantity:10,soldQuantity:3,closingQuantity:8}).variance,1);
 assert.throws(()=>reconcileInventory({openingQuantity:1.5,closingQuantity:1}),/safe integers/);
});
test("event deposits, charges and payments calculate outstanding balance",()=>{
 assert.deepEqual(calculateEventBalance({depositPaise:20000,chargesPaise:50000,paymentsPaise:10000}),{totalDuePaise:30000,paymentsPaise:10000,outstandingPaise:20000,overpaidPaise:0});
 assert.equal(calculateEventBalance({chargesPaise:10000,paymentsPaise:12000}).overpaidPaise,2000);
 assert.throws(()=>calculateEventBalance({chargesPaise:10.5}),/integer paise/);
});
test("operational records and audit events remain tenant scoped and attributable",()=>{
 assert.equal(assertTenantScope({restaurantId:"r1"},"r1"),true);
 assert.throws(()=>assertTenantScope({restaurantId:"r2"},"r1"),/outside/);
 const event=normalizeOperationalAuditEvent({restaurantId:"r1",actorId:"u1",entityType:"reservation",entityId:"b1",action:"check_in",occurredAt:"2026-12-20T10:00:00Z",metadata:{room:"101"}});
 assert.equal(event.metadata.room,"101");
 assert.throws(()=>normalizeOperationalAuditEvent({restaurantId:"r1",entityType:"order",entityId:"o1",action:"paid",occurredAt:"invalid"}),/missing required/);
});
