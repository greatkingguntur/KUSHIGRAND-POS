(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="kitchen"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format((n||0)/100);
let rid="",busy=false,initialized=false,stationRoutes=new Map(),stationNames=new Map(),pollHandle=null;
const esc=s=>String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
function message(s,error=false){const e=$("[data-kitchen-message]");e.textContent=s;e.hidden=!s;e.dataset.error=error?"true":"false";}
function label(s){return ({new:"New",accepted:"Accepted",preparing:"Preparing",ready:"Ready",served:"Served",cancelled:"Cancelled",pending:"Pending"})[s]||s;}
function isMissingOptionalTable(error){
 const text=String(error?.message||"")+" "+String(error?.details||"");
 return error?.code==="42P01"||error?.code==="PGRST205"||/could not find the table .* in the schema cache|relation .* does not exist/i.test(text);
}
async function load(){
 if(!client||!rid)throw new Error("Kitchen account service is unavailable.");
 // Tickets are the source of truth. Never let optional station-routing
 // configuration prevent the kitchen from receiving or displaying orders.
 const ticketResult=await client.from("kitchen_tickets")
  .select("id,ticket_number,status,station,received_at,restaurant_orders!inner(id,order_number,status,source,table_id,customer_name,notes,created_at,dining_tables(name),restaurant_order_items(id,menu_item_id,item_name,quantity,unit_price_paise,special_instructions,status,options))")
  .eq("restaurant_id",rid).in("status",["new","accepted","preparing"]).order("received_at",{ascending:true});
 if(ticketResult.error)throw ticketResult.error;
 const tickets=ticketResult.data||[];
 const deliveryByOrder=new Map();
 const orderIds=tickets.filter(t=>t.restaurant_orders?.source==="delivery").map(t=>t.restaurant_orders.id);
 if(orderIds.length){const dr=await client.from("delivery_orders").select("restaurant_order_id,delivery_address,priority").eq("restaurant_id",rid).in("restaurant_order_id",orderIds);if(dr.error)throw dr.error;(dr.data||[]).forEach(d=>deliveryByOrder.set(d.restaurant_order_id,d));}
 let routingWarning="";
 const [routeResult,stationResult]=await Promise.all([
  client.from("menu_item_kitchen_stations").select("menu_item_id,station_id").eq("restaurant_id",rid),
  client.from("kitchen_stations").select("id,name").eq("restaurant_id",rid).eq("is_active",true).order("sort_order")
 ]);
 if(routeResult.error||stationResult.error){
  const missing=[routeResult.error,stationResult.error].filter(Boolean).some(isMissingOptionalTable);
  if(!missing)throw routeResult.error||stationResult.error;
  stationRoutes=new Map();stationNames=new Map();
  routingWarning="Kitchen station setup is not available yet. Showing all incoming orders in the main queue.";
 }else{
  stationRoutes=new Map((routeResult.data||[]).map(r=>[r.menu_item_id,r.station_id]));
  stationNames=new Map((stationResult.data||[]).map(s=>[s.id,s.name]));
 }
 const filter=$("[data-kitchen-station-filter]");
 const selected=filter.value;
 const stations=[...new Set([...stationNames.values(),...tickets.map(t=>String(t.station||"Main"))])].sort((a,b)=>a.localeCompare(b));
 filter.innerHTML='<option value="">All stations</option>'+stations.map(x=>'<option value="'+esc(x)+'">'+esc(x)+'</option>').join("");
 filter.value=stations.includes(selected)?selected:"";
 const visible=filter.value?tickets.filter(t=>{
  const items=t.restaurant_orders.restaurant_order_items||[];
  return items.some(i=>stationNames.get(stationRoutes.get(i.menu_item_id))===filter.value)||
   (!items.some(i=>stationRoutes.has(i.menu_item_id))&&String(t.station||"Main")===filter.value);
 }):tickets;
 $("[data-kitchen-queue]").innerHTML=visible.map(t=>{
  const o=t.restaurant_orders,delivery=deliveryByOrder.get(o.id),items=(o.restaurant_order_items||[]).filter(i=>{
   if(!filter.value)return true;
   const routed=stationNames.get(stationRoutes.get(i.menu_item_id));
   return routed?routed===filter.value:String(t.station||"Main")===filter.value;
  });
  return '<article class="ticket" data-ticket="'+t.id+'"><header><div><span class="eyebrow">KOT #'+t.ticket_number+'</span><h2>Order #'+o.order_number+'</h2><p>'+esc(o.source==="delivery"?"Delivery":o.source==="room_service"?"Hotel / Room Service":(o.dining_tables?.name||"Takeaway"))+" · "+esc(t.station)+(delivery?" · "+esc((delivery.priority||"normal").toUpperCase())+" priority":"")+' · '+label(t.status)+'</p></div><time>'+new Date(t.received_at).toLocaleTimeString("en-IN",{hour:"2-digit",minute:"2-digit"})+'</time></header>'+(o.customer_name?'<p><b>Customer:</b> '+esc(o.customer_name)+'</p>':'')+(delivery?'<p><b>Delivery address:</b> '+esc(delivery.delivery_address?.address_line||'')+', '+esc(delivery.delivery_address?.area||'')+' '+esc(delivery.delivery_address?.postal_code||'')+'</p>':'')+(o.notes?'<p><b>Order notes:</b> '+esc(o.notes)+'</p>':'')+'<div class="ticket-items">'+items.map(i=>'<div class="ticket-item"><div><b>'+esc(i.item_name)+' × '+Number(i.quantity)+'</b><small>'+esc(i.special_instructions||"")+'</small><span class="item-state">'+label(i.status)+'</span></div><div class="item-actions">'+(i.status==="pending"?'<button data-item="'+i.id+'" data-status="preparing">Start</button>':"")+(i.status==="preparing"?'<button data-item="'+i.id+'" data-status="ready">Ready</button>':"")+(["pending","preparing"].includes(i.status)?'<button class="quiet" data-item="'+i.id+'" data-status="cancelled">Cancel</button>':"")+'</div></div>').join("")+'</div></article>';
 }).join("")||'<div class="empty"><h2>Kitchen is clear</h2><p>New waiter and billing orders will appear here automatically.</p></div>';
 $("[data-kitchen-count]").textContent=String(visible.length)+" / "+String(tickets.length);
 if(routingWarning)message(routingWarning,false);
 else if($("[data-kitchen-message]").dataset.error!=="true")message("");
}
async function update(item,status){
 if(busy)return;busy=true;message("Updating item…");
 try{const {error}=await client.rpc("update_kitchen_item_status",{p_restaurant_id:rid,p_order_item_id:item,p_status:status});if(error)throw error;message("Item updated.");await load();}
 catch(e){message(e.message||"Could not update item.",true);}
 finally{busy=false;}
}
function init(){
 if(initialized)return;initialized=true;
 if(!client){message("Account service unavailable.",true);return;}
 rid=root.dataset.restaurantId||"";if(!rid)return;
 window.addEventListener("funtastik:workspace-refresh",()=>load().catch(e=>message(e.message||"Realtime refresh failed.",true)));
 // Realtime is best-effort; poll as a fallback so new KOTs appear even
 // when the Supabase Realtime publication/channel is not configured.
 pollHandle=window.setInterval(()=>{
  if(document.visibilityState==="visible")load().catch(e=>message(e.message||"Could not refresh kitchen queue.",true));
 },10000);
 document.addEventListener("visibilitychange",()=>{
  if(document.visibilityState==="visible")load().catch(e=>message(e.message||"Could not refresh kitchen queue.",true));
 });
 $("[data-kitchen-queue]").addEventListener("click",e=>{const b=e.target.closest("button[data-item]");if(b)update(b.dataset.item,b.dataset.status);});
 $("[data-kitchen-station-filter]").addEventListener("change",()=>load().catch(e=>message(e.message||"Could not filter kitchen queue.",true)));
 $("[data-kitchen-refresh]").onclick=()=>load().then(()=>message("Kitchen queue refreshed.")).catch(e=>message(e.message,true));
 load().catch(e=>message(e.message||"Could not load kitchen tickets.",true));
}
document.addEventListener("funtastik:workspace-ready",init,{once:true});if(root.dataset.restaurantId)init();
})();
