import { test, expect } from "@playwright/test";
test("Waiter POS submits a table order with menu quantities",async({page})=>{
 await page.goto("/web/pos/index.html");
 await page.evaluate(()=>document.querySelector("#terminal").classList.remove("hidden"));
 await page.evaluate(async()=>{
  const {mountWaiterWorkspace}=await import("/web/pos/js/waiter-workspace.js");
  window.__waiter={calls:[],occupied:false};
  const menuItem={id:"menu-1",name:"Masala Dosa",price_paise:5000,is_available:true,optionGroups:[]};
  const table={id:"table-1",name:"T1",section:"Main",capacity:4,status:window.__waiter.occupied?"occupied":"available"};
  const query=(name)=>({select(){return this;},eq(){return this;},neq(){return this;},not(){return this;},order(){return this;},limit(){return this;},in(){return this;},then(resolve){let data=[];if(name==="dining_tables")data=[{...table,status:window.__waiter.occupied?"occupied":"available"}];if(name==="menu_categories")data=[];if(name==="menu_items")data=[menuItem];if(name==="menu_item_options"||name==="menu_option_groups")data=[];if(name==="restaurant_orders")data=window.__waiter.order?[window.__waiter.order]:[];resolve({data,error:null});}});
  const client={from(name){return query(name);},rpc:async(name,args)=>{window.__waiter.calls.push({name,args});window.__waiter.occupied=true;window.__waiter.order={id:"order-1",order_number:88,status:"submitted",table_id:"table-1"};return {data:"order-1",error:null};},channel(){return {on(){return this;},subscribe(){return this;}};},removeChannel:async()=>({})};
  window.__disposeWaiter=await mountWaiterWorkspace({client,restaurant:{id:"restaurant-1",name:"Demo Restaurant",role:"server"}});
 });
 const waiter=page.locator("#waiterWorkspace");
 await expect(waiter).toContainText("Masala Dosa");
 await waiter.locator("select").first().selectOption("table-1");
 await waiter.locator('input[aria-label="Quantity for Masala Dosa"]').fill("2");
 await waiter.getByRole("button",{name:"Send order to kitchen"}).click();
 await expect(waiter).toContainText("Order submitted to kitchen. Order reference: order-1");
 await expect(waiter).toContainText("#88");
 const call=await page.evaluate(()=>window.__waiter.calls[0]);
 expect(call.name).toBe("place_waiter_order");
 expect(call.args).toMatchObject({p_restaurant_id:"restaurant-1",p_table_id:"table-1",p_guest_count:2,p_items:[{menu_item_id:"menu-1",quantity:2,option_ids:[]}]});
 await page.evaluate(()=>window.__disposeWaiter?.());
});
test("Waiter POS rejects a fractional quantity before calling the order RPC",async({page})=>{
 await page.goto("/web/pos/index.html");
 await page.evaluate(()=>document.querySelector("#terminal").classList.remove("hidden"));
 await page.evaluate(async()=>{
  const {mountWaiterWorkspace}=await import("/web/pos/js/waiter-workspace.js");
  window.__waiter={calls:[]};
  const query=(name)=>({select(){return this;},eq(){return this;},neq(){return this;},not(){return this;},order(){return this;},limit(){return this;},in(){return this;},then(resolve){const data=name==="dining_tables"?[{id:"table-1",name:"T1",section:"Main",capacity:4,status:"available"}]:name==="menu_items"?[{id:"menu-1",name:"Masala Dosa",price_paise:5000,is_available:true,optionGroups:[]}]:[];resolve({data,error:null});}});
  const client={from:query,rpc:async(name,args)=>{window.__waiter.calls.push({name,args});return {data:null,error:null};},channel(){return {on(){return this;},subscribe(){return this;}};},removeChannel:async()=>({})};
  await mountWaiterWorkspace({client,restaurant:{id:"restaurant-1",name:"Demo Restaurant",role:"server"}});
 });
 const waiter=page.locator("#waiterWorkspace");
 await waiter.locator("select").first().selectOption("table-1");
 await waiter.locator('input[aria-label="Quantity for Masala Dosa"]').fill("1.5");
 await waiter.getByRole("button",{name:"Send order to kitchen"}).click();
 await expect(waiter).toContainText("whole number between 1 and 100");
 expect(await page.evaluate(()=>window.__waiter.calls.length)).toBe(0);
});
