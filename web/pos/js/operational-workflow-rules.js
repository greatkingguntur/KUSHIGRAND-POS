/**
 * Shared acceptance rules for restaurant and hospitality operational workflows.
 * These functions validate commands; persistence and authorization remain server-side.
 */
export const SERVICE_MODES = Object.freeze(["dine_in","takeaway","delivery"]);
export const KITCHEN_STATES = Object.freeze(["queued","accepted","preparing","ready","served","cancelled"]);
export const KITCHEN_TRANSITIONS = Object.freeze({
  queued:["accepted","cancelled"], accepted:["preparing","cancelled"],
  preparing:["ready","cancelled"], ready:["served"], served:[], cancelled:[]
});
export const ROOM_STATES = Object.freeze(["available","reserved","occupied","cleaning","maintenance","checkout_pending"]);
export const ROOM_TRANSITIONS = Object.freeze({
  available:["reserved","occupied","maintenance"],
  reserved:["available","occupied","maintenance"],
  occupied:["checkout_pending","maintenance"],
  checkout_pending:["cleaning","occupied"],
  cleaning:["available","maintenance"],
  maintenance:["available","cleaning"],
});
export function transitionAllowed(map,from,to){
  return Boolean(map[String(from??"").trim().toLowerCase()]?.includes(String(to??"").trim().toLowerCase()));
}
export function validateOrderCommand(order){
  if(!order||typeof order!=="object") throw new TypeError("Order is required.");
  if(!order.restaurantId||!order.orderId) throw new Error("Restaurant and order identifiers are required.");
  if(!SERVICE_MODES.includes(order.serviceMode)) throw new Error("Unsupported service mode.");
  if(order.serviceMode==="dine_in"&&!order.tableId) throw new Error("Dine-in orders require a table.");
  if(!Array.isArray(order.items)||order.items.length===0) throw new Error("An order must contain at least one item.");
  for(const item of order.items){
    if(!item.itemId||!Number.isSafeInteger(item.quantity)||item.quantity<=0||
       !Number.isSafeInteger(item.unitPricePaise)||item.unitPricePaise<0)
      throw new Error("Order items require an item ID, positive whole quantity and non-negative integer paise price.");
  }
  return true;
}
export function validateTableAllocationChange({restaurantId,sourceTableIds,targetTableId,activeOrderIds=[]}){
  if(!restaurantId||!targetTableId||!Array.isArray(sourceTableIds)||sourceTableIds.length===0)
    throw new Error("Restaurant, source tables and target table are required.");
  if(sourceTableIds.includes(targetTableId)) throw new Error("Target table cannot also be a source table.");
  if(new Set(sourceTableIds).size!==sourceTableIds.length) throw new Error("Source tables must be unique.");
  if(!Array.isArray(activeOrderIds)) throw new Error("Active order references must be an array.");
  return {restaurantId,sourceTableIds:[...sourceTableIds],targetTableId,activeOrderIds:[...activeOrderIds]};
}
export function routeKitchenTicket(ticket,stations){
  if(!ticket?.restaurantId||!ticket?.ticketId||!Array.isArray(ticket.items)||ticket.items.length===0)
    throw new Error("A restaurant-scoped ticket with items is required.");
  const known=new Set(stations.map(x=>x.stationId));
  return ticket.items.map(item=>{
    if(!item.itemId||!item.stationId||!known.has(item.stationId)) throw new Error("Every kitchen item must reference a configured station.");
    return {itemId:item.itemId,stationId:item.stationId,quantity:item.quantity};
  });
}
export function reconcileInventory({openingQuantity,receivedQuantity=0,soldQuantity=0,wastageQuantity=0,adjustmentQuantity=0,closingQuantity}){
  const values=[openingQuantity,receivedQuantity,soldQuantity,wastageQuantity,adjustmentQuantity,closingQuantity];
  if(values.some(v=>!Number.isSafeInteger(v))) throw new TypeError("Inventory quantities must be safe integers in the configured base unit.");
  const expected=openingQuantity+receivedQuantity-soldQuantity-wastageQuantity+adjustmentQuantity;
  return {expectedClosingQuantity:expected,actualClosingQuantity:closingQuantity,variance:closingQuantity-expected,balanced:closingQuantity===expected};
}
export function calculateEventBalance({depositPaise=0,chargesPaise=0,paymentsPaise=0,refundsPaise=0}){
  const values=[depositPaise,chargesPaise,paymentsPaise,refundsPaise];
  if(values.some(v=>!Number.isSafeInteger(v)||v<0)) throw new TypeError("Event amounts must be non-negative integer paise.");
  const totalDue=chargesPaise-depositPaise-refundsPaise;
  const outstandingPaise=Math.max(0,totalDue-paymentsPaise);
  return {totalDuePaise:Math.max(0,totalDue),paymentsPaise,outstandingPaise,overpaidPaise:Math.max(0,paymentsPaise-totalDue)};
}
export function assertTenantScope(record,restaurantId){
  if(!record||!restaurantId||record.restaurantId!==restaurantId) throw new Error("Record is outside the active restaurant tenant.");
  return true;
}
export function normalizeOperationalAuditEvent(event){
  const allowed=["create","update","status_change","transfer","merge","split","receive","consume","wastage","reconcile","check_in","check_out","charge","payment","refund","cancel"];
  if(!event?.restaurantId||!event.actorId||!event.entityType||!event.entityId||!allowed.includes(event.action))
    throw new Error("Operational audit event is missing required scope or action.");
  if(!Number.isFinite(Date.parse(event.occurredAt))) throw new Error("Audit event requires a valid occurrence timestamp.");
  if(event.metadata!==undefined&&(!event.metadata||typeof event.metadata!=="object"||Array.isArray(event.metadata)))
    throw new Error("Audit metadata must be an object.");
  return Object.freeze({...event,metadata:Object.freeze({...event.metadata})});
}
