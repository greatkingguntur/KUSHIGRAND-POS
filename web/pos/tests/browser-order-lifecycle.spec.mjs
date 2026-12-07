import { test, expect } from "@playwright/test";
test("Waiter order appears in Kitchen POS and completes its item lifecycle",async({page})=>{
 await page.goto("/web/pos/index.html");
 await page.evaluate(()=>document.querySelector("#terminal").classList.remove("hidden"));
 await page.evaluate(async()=>{
  const {mountWaiterWorkspace}=await import("/web/pos/js/waiter-workspace.js");
  const {mountKitchenWorkspace}=await import("/web/pos/js/kitchen-workspace.js");
  const state={tableStatus:"available",order:null,itemStatus:"pending",calls:[]};
  const menuItem={id:"menu-1",name:"Masala Dosa",price_paise:5000,is_available:true,optionGroups:[]};
  const orderItem={id:"line-1",item_name:"Masala Dosa",quantity:1,unit_price_paise:5000,special_instructions:"No onion",get status(){return state.itemStatus;}};
  const query=(table)=>({select(){return this;},eq(){return this;},neq(){return this;},not(){return this;},order(){return this;},limit(){return this;},in(){return this;},then(resolve){
   let data=[];
   if(table==="dining_tables")data=[{id:"table-1",name:"T1",section:"Main",capacity:4,status:state.tableStatus}];
   if(table==="menu_items")data=[menuItem];
   if(table==="menu_categories"||table==="menu_item_options"||table==="menu_option_groups")data=[];
   if(table==="restaurant_orders")data=state.order?[{id:state.order.id,order_number:state.order.order_number,status:state.order.status,table_id:"table-1",guest_count:2,notes:"Less spicy",restaurant_order_items:[orderItem]}]:[];
   if(table==="kitchen_tickets")data=state.order?[{id:"ticket-1",ticket_number:12,status:state.itemStatus==="ready"?"ready":state.itemStatus==="preparing"?"preparing":"new",station:"Main",received_at:"2026-12-07T10:00:00Z",restaurant_orders:{id:state.order.id,order_number:state.order.order_number,status:state.order.status,table_id:"table-1",notes:"Less spicy",restaurant_order_items:[orderItem]}}]:[];
   resolve({data,error:null});
  }});
  const client={from:query,rpc:async(name,args)=>{
   state.calls.push({name,args});
   if(name==="place_waiter_order"){state.tableStatus="occupied";state.order={id:"order-1",order_number:12,status:"submitted"};return {data:"order-1",error:null};}
   if(name==="update_kitchen_item_status"){state.itemStatus=args.p_status;return {data:null,error:null};}
   return {data:null,error:null};
  },channel(){return {on(){return this;},subscribe(){return this;}};},removeChannel:async()=>({})};
  window.__lifecycleState=state;
  window.__disposeWaiter=await mountWaiterWorkspace({client,restaurant:{id:"restaurant-1",name:"Demo Restaurant",role:"server"}});
  window.__lifecycleClient=client;
  window.__mountKitchen=()=>mountKitchenWorkspace({client,restaurant:{id:"restaurant-1",name:"Demo Restaurant",role:"kitchen"}});
 });
 const waiter=page.locator("#waiterWorkspace");
 await waiter.locator("select").first().selectOption("table-1");
 await waiter.locator('input[aria-label="Quantity for Masala Dosa"]').fill("1");
 await waiter.getByRole("button",{name:"Send order to kitchen"}).click();
 await expect(waiter).toContainText("Order submitted to kitchen.");
 await expect(waiter).toContainText("#12");
 await page.evaluate(async()=>{window.__disposeKitchen=await window.__mountKitchen();});
 const kitchen=page.locator("#kitchenWorkspace");
 await expect(kitchen).toContainText("KOT #12");
 await expect(kitchen).toContainText("1 × Masala Dosa");
 await kitchen.getByRole("button",{name:"Start"}).click();
 await expect(kitchen).toContainText("preparing");
 await kitchen.getByRole("button",{name:"Mark ready"}).click();
 await expect(kitchen).toContainText("ready");
 const statuses=await page.evaluate(()=>window.__lifecycleState.calls.filter(call=>call.name==="update_kitchen_item_status").map(call=>call.args.p_status));
 expect(statuses).toEqual(["preparing","ready"]);
 await page.evaluate(()=>{window.__disposeWaiter?.();window.__disposeKitchen?.();});
});
