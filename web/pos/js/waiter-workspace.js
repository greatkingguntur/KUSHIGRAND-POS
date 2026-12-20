import { selectedOptionIds, validateOptionSelection } from "./waiter-option-policy.js";
import { loadMenu } from "./menu-repository.js";
import { loadDiningTables } from "./table-repository.js";
import { subscribeRestaurantChanges, serializeRefresh } from "./realtime.js";
import { validateGuestCount, validateOrderQuantity } from "./waiter-order-policy.js";

const money = value => "₹" + (Number(value || 0) / 100).toFixed(2);
const node = (tag, value, cls) => { const n=document.createElement(tag); if(value!==undefined)n.textContent=value; if(cls)n.className=cls; return n; };

export async function mountWaiterWorkspace({client,restaurant}) {
  if(!client||!restaurant?.id) throw new Error("Waiter POS requires a restaurant context.");
  if(!["owner","manager","server"].includes(restaurant.role)) throw new Error("Your role cannot access Waiter POS.");
  let root=document.getElementById("waiterWorkspace");
  if(!root){root=document.createElement("section");root.id="waiterWorkspace";root.className="card";document.getElementById("terminal").after(root);}
  root.replaceChildren();
  const heading=node("div",undefined,"row between");heading.append(node("div","WAITER POS · "+restaurant.name,"eyebrow"));
  const refreshButton=node("button","Refresh","secondary");heading.append(refreshButton);root.append(heading);
  const message=node("div","Loading tables and menu…","notice");message.setAttribute("aria-live","polite");root.append(message);
  const setMessage=(value,type="notice")=>{message.className=type;message.textContent=value;};
  const grid=node("div",undefined,"workspace-grid");root.append(grid);
  const orderPanel=node("div",undefined,"workspace");const orderHeading=node("strong","Create table order");orderPanel.append(orderHeading);
  const form=node("form");grid.append(orderPanel);orderPanel.append(form);
  const field=(label,control)=>{const wrap=node("div",undefined,"field");wrap.append(node("label",label),control);form.append(wrap);return control;};
  const tableSelect=field("Available table",node("select"));tableSelect.required=true;
  const guests=field("Guest count",node("input"));guests.type="number";guests.min="1";guests.max="100";guests.value="2";
  const customer=field("Customer name (optional)",node("input"));customer.maxLength=120;
  const notes=field("Order notes",node("input"));notes.maxLength=500;
  const itemsWrap=node("div",undefined,"workspace");itemsWrap.append(node("strong","Menu items"));form.append(itemsWrap);
  const itemRows=[];
  const submit=node("button","Send order to kitchen");submit.type="submit";form.append(submit);
  const queue=node("div",undefined,"workspace");queue.append(node("strong","Active orders"));grid.append(queue);
  const renderMenu=(menu)=>{
    itemsWrap.replaceChildren(node("strong","Menu items"));itemRows.length=0;
    for(const item of menu.items.filter(x=>x.is_available)){
      const row=node("div",undefined,"restaurant"),info=node("div");info.append(node("strong",item.name),node("div",money(item.price_paise),"muted"));
      const qty=node("input");qty.type="number";qty.min="0";qty.max="100";qty.step="any";qty.value="0";qty.setAttribute("aria-label","Quantity for "+item.name);
      const groupControls=[];
      for(const group of (item.optionGroups||[])){
        const groupWrap=node("div",undefined,"field");
        const label=node("label",group.name+(group.is_required?" · Required":" · Optional"));
        const options=node("select");options.multiple=group.selection_mode==="multiple";options.size=options.multiple?Math.min(4,Math.max(2,group.max_selections)):1;if(!options.multiple){options.append(new Option("Choose "+group.name,""));options.required=Boolean(group.is_required);}
        options.setAttribute("aria-label",group.name+" for "+item.name);
        for(const option of group.options.filter(x=>x.is_active)){
          const suffix=option.price_delta_paise===0?"":" ("+(option.price_delta_paise>0?"+":"")+money(option.price_delta_paise)+")";
          options.append(new Option(option.name+suffix,option.id));
        }
        groupWrap.append(label,options);row.append(groupWrap);groupControls.push({group,options});
      }
      row.append(info,qty);itemsWrap.append(row);itemRows.push({item,qty,groupControls});
    }
  };
  const load=serializeRefresh(async()=>{
    try{
      const [tables,menu,ordersResult]=await Promise.all([
        loadDiningTables(client,restaurant.id),
        loadMenu(client,restaurant.id),
        client.from("restaurant_orders").select("id,order_number,status,table_id,guest_count,created_at").eq("restaurant_id",restaurant.id).not("status","in","(completed,cancelled,voided)").order("created_at",{ascending:false}).limit(30)
      ]);
      if(ordersResult.error)throw ordersResult.error;
      tableSelect.replaceChildren();
      for(const table of tables.filter(t=>t.status==="available"))tableSelect.append(new Option(table.name+" · "+table.section+" · "+table.capacity+" seats",table.id));
      renderMenu(menu);
      queue.replaceChildren(node("strong","Active orders"));
      for(const order of ordersResult.data||[]){const table=tables.find(t=>t.id===order.table_id);const row=node("div",undefined,"restaurant");row.append(node("div","#"+order.order_number+" · "+(table?.name||"Takeaway")),node("span",order.status,"tag"));queue.append(row);}
      if(!ordersResult.data?.length)queue.append(node("p","No active orders.","muted"));
      setMessage("Tables, menu and active orders are up to date.","success");
    }catch(error){setMessage(error.message||"Unable to load Waiter POS.","error");}
  });
  form.addEventListener("submit",async event=>{
    event.preventDefault();const guestCount=Number(guests.value);const guestIssue=validateGuestCount(guestCount);if(guestIssue){setMessage(guestIssue,"error");return;}
    const selected=itemRows.filter(row=>Number(row.qty.value)>0);
    for(const row of selected){const issue=validateOrderQuantity(Number(row.qty.value));if(issue){setMessage(issue+" for "+row.item.name+".","error");return;}}
    if(!tableSelect.value){setMessage("Select an available table.","error");return;}
    if(!selected.length){setMessage("Add at least one menu item.","error");return;}
    for(const row of selected){
      for(const control of row.groupControls){
        const ids=selectedOptionIds(control.options);const issue=validateOptionSelection(control.group,ids.length);
        if(issue){setMessage(issue+" in "+control.group.name+" for "+row.item.name+".","error");return;}
      }
    }
    submit.disabled=true;
    try{
      const payload=selected.map(row=>({menu_item_id:row.item.id,quantity:Number(row.qty.value),option_ids:row.groupControls.flatMap(control=>selectedOptionIds(control.options)),special_instructions:""}));
      const {data,error}=await client.rpc("place_waiter_order",{p_restaurant_id:restaurant.id,p_table_id:tableSelect.value,p_guest_count:guestCount,p_customer_name:customer.value.trim(),p_notes:notes.value.trim(),p_items:payload});
      if(error)throw error;
      form.reset();guests.value="2";await load();setMessage("Order submitted to kitchen. Order reference: "+data,"success");
    }catch(error){setMessage(error.message||"Order could not be submitted.","error");}
    finally{submit.disabled=false;}
  });
  refreshButton.addEventListener("click",load);
  const unsubscribe=subscribeRestaurantChanges(client,restaurant.id,change=>{if(["dining_tables","menu_categories","menu_items","menu_item_options","restaurant_orders"].includes(change.table))void load();},["dining_tables","menu_categories","menu_items","menu_item_options","restaurant_orders"]);
  await load();
  return()=>{unsubscribe();root.remove();};
}
