import { test, expect } from "@playwright/test";
test("Kitchen POS advances order items through preparing and ready",async({page})=>{
 await page.goto("/web/pos/index.html");
 await page.evaluate(()=>{const terminal=document.querySelector("#terminal");terminal.classList.remove("hidden");});
 await page.evaluate(async()=>{
  const {mountKitchenWorkspace}=await import("/web/pos/js/kitchen-workspace.js");
  window.__kitchenState={status:"pending",calls:[]};
  const item={id:"item-1",item_name:"Masala Dosa",quantity:2,unit_price_paise:5000,special_instructions:"No onion",get status(){return window.__kitchenState.status;}};
  const ticket={id:"ticket-1",ticket_number:7,status:"new",station:"Main",received_at:"2026-12-07T10:00:00Z",restaurant_orders:{id:"order-1",order_number:42,status:"submitted",table_id:"table-1",notes:"Less spicy",restaurant_order_items:[item]}};
  const query={select(){return this;},eq(){return this;},not(){return this;},order(){return this;},limit(){return this;},then(resolve){resolve({data:[ticket],error:null});}};
  const client={from(){return query;},rpc:async(name,args)=>{window.__kitchenState.calls.push({name,args});if(args.p_status==="preparing")window.__kitchenState.status="preparing";if(args.p_status==="ready")window.__kitchenState.status="ready";return {data:null,error:null};},channel(){return {on(){return this;},subscribe(){return this;}};},removeChannel:async()=>({})};
  window.__disposeKitchen=await mountKitchenWorkspace({client,restaurant:{id:"restaurant-1",name:"Demo Restaurant",role:"kitchen"}});
 });
 const kitchen=page.locator("#kitchenWorkspace");
 await expect(kitchen).toContainText("KOT #7");
 await expect(kitchen).toContainText("2 × Masala Dosa");
 await expect(kitchen).toContainText("No onion");
 await kitchen.getByRole("button",{name:"Start"}).click();
 await expect(kitchen).toContainText("preparing");
 await kitchen.getByRole("button",{name:"Mark ready"}).click();
 await expect(kitchen).toContainText("ready");
 const calls=await page.evaluate(()=>window.__kitchenState.calls);
 expect(calls.map(call=>call.args.p_status)).toEqual(["preparing","ready"]);
 await page.evaluate(()=>window.__disposeKitchen?.());
});
test("Kitchen POS refuses to mount for a cashier role",async({page})=>{
 await page.goto("/web/pos/index.html");
 await expect(page.evaluate(async()=>{
  const {mountKitchenWorkspace}=await import("/web/pos/js/kitchen-workspace.js");
  try{await mountKitchenWorkspace({client:{},restaurant:{id:"restaurant-1",role:"cashier"}});return false;}catch(error){return error.message;}
 })).resolves.toContain("cannot access Kitchen POS");
});
