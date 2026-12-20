import { beginKitchenItemUpdate } from "./kitchen-action-policy.js";
import { subscribeRestaurantChanges, serializeRefresh } from "./realtime.js";
const node=(t,v,c)=>{const n=document.createElement(t);if(v!==undefined)n.textContent=v;if(c)n.className=c;return n;};
export async function mountKitchenWorkspace({client,restaurant}){
 if(!client||!restaurant?.id)throw new Error("Kitchen POS requires a restaurant context.");
 if(!["owner","manager","kitchen"].includes(restaurant.role))throw new Error("Your role cannot access Kitchen POS.");
 let root=document.getElementById("kitchenWorkspace");if(!root){root=document.createElement("section");root.id="kitchenWorkspace";root.className="card";document.getElementById("terminal").after(root);}root.replaceChildren();
 const header=node("div",undefined,"row between");header.append(node("div","KITCHEN POS · "+restaurant.name,"eyebrow"));const refresh=node("button","Refresh","secondary");header.append(refresh);root.append(header);
 const message=node("div","Loading kitchen tickets…","notice");message.setAttribute("aria-live","polite");root.append(message);
 const queue=node("div",undefined,"workspace-grid");root.append(queue);
 const setMessage=(v,c="notice")=>{message.className=c;message.textContent=v;};
 const pendingItems=new Set();
 const move=async(item,status)=>{if(!beginKitchenItemUpdate(pendingItems,item.id))return;try{setMessage("Updating "+item.item_name+"…");const {error}=await client.rpc("update_kitchen_item_status",{p_restaurant_id:restaurant.id,p_order_item_id:item.id,p_status:status});if(error)throw error;setMessage("Kitchen item updated.","success");await load();}catch(e){setMessage(e.message||"Unable to update kitchen item.","error");}finally{pendingItems.delete(item.id);}};
 const load=serializeRefresh(async()=>{
  try{
   const {data,error}=await client.from("kitchen_tickets").select("id,ticket_number,status,station,received_at,started_at,ready_at,restaurant_orders!inner(id,order_number,status,table_id,notes,source,hospitality_room_id,hospitality_stay_id,web_pos_hall_booking_id,restaurant_order_items(id,item_name,quantity,unit_price_paise,special_instructions,status),kitchen_ticket_items(id,order_item_id,quantity,status,kitchen_note))").eq("restaurant_id",restaurant.id).not("status","in","(ready,served,cancelled)").order("received_at",{ascending:true}).limit(100);
   if(error)throw error;queue.replaceChildren();
   const orderIds=(data||[]).map(t=>{const o=Array.isArray(t.restaurant_orders)?t.restaurant_orders[0]:t.restaurant_orders;return o?.id;}).filter(Boolean);
   let contextMap=new Map();
   if(orderIds.length&&client.functions?.invoke){try{const {data:ctx,error:ctxError}=await client.functions.invoke("hospitality-kitchen-context",{body:{restaurant_id:restaurant.id,order_ids:orderIds}});if(!ctxError&&ctx?.contexts)contextMap=new Map(ctx.contexts.map(x=>[x.order_id,x]));}catch{/* Keep existing KOT rendering available if Hospitality context is not deployed yet. */}}
   for(const ticket of data||[]){
    const order=Array.isArray(ticket.restaurant_orders)?ticket.restaurant_orders[0]:ticket.restaurant_orders;if(!order)continue;
    const card=node("div",undefined,"workspace");const title=node("div",undefined,"row between");const context=contextMap.get(order.id)||{source:order.source||"table"};
    const sourceLabel=context.source==="room_service"?"Room Service":context.source==="function_hall"?"Function Hall":"Table";
    title.append(node("strong","KOT #"+ticket.ticket_number+" · Order #"+order.order_number),node("span",ticket.status,"tag"));card.append(title);
    let reference=sourceLabel;if(context.source==="room_service")reference+=" · Room "+(context.room_number||"—")+" · "+(context.guest_name||"Guest");else if(context.source==="function_hall")reference+=" · "+(context.event_name||"Event")+" · "+(context.booking_reference||"");
    card.append(node("div",reference,"tag"));
    card.append(node("div","Station: "+ticket.station+" · Received "+new Date(ticket.received_at).toLocaleTimeString(),"muted"));
    if(order.notes)card.append(node("p","Order notes: "+order.notes));
    const routedItems=new Map((ticket.kitchen_ticket_items||[]).map(kot=>[kot.order_item_id,kot]));
    for(const item of order.restaurant_order_items||[]){
     const kotItem=routedItems.get(item.id);
     // Once routed KOT rows exist, show only the lines assigned to this station.
     if(routedItems.size&&!kotItem)continue;
     const itemStatus=kotItem?(kotItem.status==="queued"?"pending":kotItem.status):item.status;
     const itemQuantity=Number(kotItem?.quantity??item.quantity);
     const kitchenNote=kotItem?.kitchen_note||item.special_instructions;
     const row=node("div",undefined,"restaurant");const details=node("div");details.append(node("strong",itemQuantity+" × "+item.item_name),node("div",itemStatus+(kitchenNote?" · "+kitchenNote:""),"muted"));row.append(details);
     const controls=node("div",undefined,"row");
     if(itemStatus==="pending")controls.append(button("Start",()=>move(item,"preparing")));
     if(itemStatus==="preparing")controls.append(button("Mark ready",()=>move(item,"ready")));
     if(["pending","preparing"].includes(itemStatus))controls.append(button("Cancel item",()=>move(item,"cancelled")));
     if(itemStatus==="ready")controls.append(node("span","Ready","tag"));
     if(itemStatus==="cancelled")controls.append(node("span","Cancelled","tag"));
     row.append(controls);card.append(row);
    }
    queue.append(card);
   }
   if(!data?.length)queue.append(node("p","No active kitchen tickets. New waiter orders will appear here.","muted"));
   setMessage("Kitchen queue is up to date.","success");
  }catch(e){setMessage(e.message||"Unable to load kitchen queue.","error");}
 });
 function button(label,handler){const b=node("button",label,"secondary");b.type="button";b.addEventListener("click",handler);return b;}
 refresh.addEventListener("click",load);
 const unsubscribe=subscribeRestaurantChanges(client,restaurant.id,c=>{if(["kitchen_tickets","restaurant_orders","restaurant_order_items","kitchen_ticket_items"].includes(c.table))void load();},["kitchen_tickets","restaurant_orders","restaurant_order_items","kitchen_ticket_items"]);
 await load();return()=>{unsubscribe();root.remove();};
}
