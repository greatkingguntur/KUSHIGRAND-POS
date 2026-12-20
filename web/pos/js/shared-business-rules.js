export const ORDER_STATUSES = Object.freeze(["draft","confirmed","kitchen","preparing","ready","served","billed","paid","closed","cancelled"]);
export const ORDER_TRANSITIONS = Object.freeze({
 draft:["confirmed","cancelled"],
 confirmed:["kitchen","cancelled"],
 kitchen:["preparing","cancelled"],
 preparing:["ready","cancelled"],
 ready:["served","billed","cancelled"],
 served:["billed","cancelled"],
 billed:["paid","cancelled"],
 paid:["closed"],
 closed:[],
 cancelled:[]
});
export const WORKSPACE_ROLES = Object.freeze({
 owner:["master","billing","waiter","kitchen","hotel","delivery"],
 manager:["master","billing","waiter","kitchen","hotel","delivery"],
 cashier:["billing","delivery"],
 server:["waiter","delivery"],
 waiter:["waiter","delivery"],
 kitchen:["kitchen"]
});
export function normalizeRole(role){
 const value=String(role??"").trim().toLowerCase();
 return value==="waiter"?"server":value;
}
export function canAccessWorkspace(role,workspace){
 const key=String(workspace??"").trim().toLowerCase();
 return Boolean(key&&WORKSPACE_ROLES[normalizeRole(role)]?.includes(key));
}
export function normalizeOrderStatus(status){
 const value=String(status??"").trim().toLowerCase().replace(/[ -]+/g,"_");
 const aliases={new:"draft",pending:"confirmed",in_kitchen:"kitchen",in_progress:"preparing",completed:"ready",complete:"ready",settled:"paid"};
 const normalized=aliases[value]??value;
 return ORDER_STATUSES.includes(normalized)?normalized:null;
}
export function canTransitionOrder(from,to){
 const current=normalizeOrderStatus(from),next=normalizeOrderStatus(to);
 return Boolean(current&&next&&ORDER_TRANSITIONS[current].includes(next));
}
export function formatPaise(amount,locale="en-IN",currency="INR"){
 if(!Number.isSafeInteger(amount))throw new TypeError("Amount must be a safe integer number of paise.");
 return new Intl.NumberFormat(locale,{style:"currency",currency}).format(amount/100);
}
