import { test, expect } from "@playwright/test";
test("Master POS creates a menu option group and a priced option",async({page})=>{
 await page.goto("/web/pos/index.html");
 await page.evaluate(()=>document.querySelector("#masterWorkspace").classList.remove("hidden"));
 await page.evaluate(async()=>{
  const {mountMasterWorkspace}=await import("/web/pos/js/master-workspace.js");
  window.__master={groups:[],options:[],calls:[]};
  const item={id:"menu-1",restaurant_id:"restaurant-1",name:"Masala Dosa",price_paise:5000,is_available:true,sort_order:0};
  const makeQuery=(table)=>{
   let payload=null;
   const query={
    select(){return this;},eq(){return this;},neq(){return this;},order(){return this;},in(){return this;},
    insert(value){payload=value;return this;},update(value){payload=value;return this;},
    then(resolve){const data=table==="menu_categories"?[]:table==="menu_items"?[item]:table==="menu_option_groups"?window.__master.groups:table==="menu_item_options"?window.__master.options:table==="dining_tables"?[]:[];resolve({data,error:null});},
    async single(){const row={id:table==="menu_option_groups"?"group-1":"option-1",...payload,is_active:true};if(table==="menu_option_groups")window.__master.groups.push(row);if(table==="menu_item_options")window.__master.options.push(row);window.__master.calls.push({table,payload});return {data:row,error:null};}
   };return query;
  };
  const client={from:makeQuery,channel(){return {on(){return this;},subscribe(){return this;}};},removeChannel:async()=>({})};
  window.__disposeMaster=await mountMasterWorkspace({client,restaurant:{id:"restaurant-1",name:"Demo Restaurant",role:"owner"}});
 });
 const master=page.locator("#masterWorkspace");
 await expect(master).toContainText("Masala Dosa");
 await master.locator("#optionGroupName").fill("Size");
 await master.locator("#optionGroupMode").selectOption("single");
 await master.locator("#optionGroupMin").fill("1");
 await master.locator("#optionGroupMax").fill("1");
 await master.locator("#optionGroupRequired").check();
 await master.locator("#optionGroupForm button[type=submit]").click();
 await expect(master.locator("#optionGroupList")).toContainText("Size");
 await master.locator("#optionName").fill("Large");
 await master.locator("#optionPriceDelta").fill("20");
 await master.locator("#optionForm button[type=submit]").click();
 await expect(master.locator("#optionList")).toContainText("Large");
 const calls=await page.evaluate(()=>window.__master.calls);
 expect(calls.map(call=>call.table)).toEqual(["menu_option_groups","menu_item_options"]);
 expect(calls[0].payload).toMatchObject({menu_item_id:"menu-1",name:"Size",is_required:true,min_selections:1,max_selections:1});
 expect(calls[1].payload).toMatchObject({menu_item_id:"menu-1",option_group_id:"group-1",option_type:"variant",name:"Large",price_delta_paise:2000});
 await page.evaluate(()=>window.__disposeMaster?.());
});
