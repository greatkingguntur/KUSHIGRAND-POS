(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="kitchen"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format((n||0)/100);
let rid="",busy=false,initialized=false,stationRoutes=new Map(),stationNames=new Map(),pollHandle=null;
const esc=s=>String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
function message(s,error=false){const e=$("[data-kitchen-message]");e.textContent=s;e.hidden=!s;e.dataset.error=error?"true":"false";}
const kitchenPrinterKey="funtastik_kitchen_printer_name";
const kitchenPrintedKey="funtastik_kitchen_printed_tickets";
let kitchenPrinterName=localStorage.getItem(kitchenPrinterKey)||"",kitchenPrinterReady=false;
function kitchenKotBytes(ticket){
 const order=ticket.restaurant_orders||{},items=(order.restaurant_order_items||[]).filter(x=>x.status!=="cancelled");
 const out=[27,64,27,97,1,27,69,1];
 const width=48,line=value=>{let v=String(value??"").normalize("NFKD").replace(/[\u0300-\u036f]/g,"").replace(/[^\x20-\x7E]/g," ");while(v.length>width){out.push(...v.slice(0,width).split("").map(c=>c.charCodeAt(0)),10);v=v.slice(width);}out.push(...v.split("").map(c=>c.charCodeAt(0)),10);};
 line("FUNTASTIK POS");line("KITCHEN ORDER TICKET");out.push(27,69,0,27,97,0);
 line("KOT #"+ticket.ticket_number+"  ORDER #"+order.order_number);
 line(String(order.source==="delivery"||order.order_type==="delivery"?"DELIVERY":order.order_type==="takeaway"||order.source==="takeaway"?"TAKEAWAY":order.order_type==="counter"||order.source==="counter"?"COUNTER":order.dining_tables?.name||"DINE IN").toUpperCase());
 if(order.customer_name)line("Customer: "+order.customer_name);
 line(new Date(ticket.received_at||order.created_at||Date.now()).toLocaleString("en-IN"));line("-----------------------------------------------");
 for(const item of items){line(String(item.quantity)+" x "+item.item_name);if(item.options?.length)line("  Add-ons: "+item.options.map(x=>x.name).join(", "));if(item.special_instructions)line("  NOTE: "+item.special_instructions);}
 line("-----------------------------------------------");line("KITCHEN COPY - NO PRICES");out.push(10,10,10,29,86,66,0);return new Uint8Array(out);
}
async function connectKitchenPrinter(){
 if(!window.qz)throw new Error("Install and start QZ Tray on the Kitchen PC, then reload this page.");
 if(!qz.websocket.isActive())await qz.websocket.connect();
 const printers=await qz.printers.find();if(!printers?.length)throw new Error("No installed printers were found on this Kitchen PC.");
 let choice=printers.includes(kitchenPrinterName)?kitchenPrinterName:"";
 if(!choice){choice=window.prompt("Choose the kitchen thermal printer:\\n"+printers.map((p,i)=>(i+1)+". "+p).join("\\n"),printers[0]);if(choice===null)throw new Error("Printer selection cancelled.");choice=choice.trim();}
 if(!printers.includes(choice))throw new Error("Select an exact printer name from the available list.");
 kitchenPrinterName=choice;localStorage.setItem(kitchenPrinterKey,choice);kitchenPrinterReady=true;
 message("Kitchen printer connected: "+choice);
}
async function printKitchenTicket(ticket){
 if(!kitchenPrinterName)return false;
 if(!window.qz)throw new Error("QZ Tray is not loaded on this Kitchen PC.");
 if(!qz.websocket.isActive())await qz.websocket.connect();
 const config=qz.configs.create(kitchenPrinterName,{encoding:"ISO-8859-1",copies:1});
 const binary=Array.from(kitchenKotBytes(ticket)).map(x=>String.fromCharCode(x)).join("");
 await qz.print(config,[{type:"raw",format:"command",data:binary}]);return true;
}
async function autoPrintNewKitchenTickets(tickets){
 let printed=[];try{printed=JSON.parse(localStorage.getItem(kitchenPrintedKey)||"[]");if(!Array.isArray(printed))printed=[];}catch{printed=[];}
 for(const ticket of tickets){
  if(printed.includes(ticket.id))continue;
  try{
   if(!kitchenPrinterName)break;
   await printKitchenTicket(ticket);
   printed.push(ticket.id);printed=printed.slice(-500);
   localStorage.setItem(kitchenPrintedKey,JSON.stringify(printed));
  }catch(error){message("KOT is visible on screen, but kitchen printing failed: "+(error.message||error),true);break;}
 }
}
function label(s){return ({new:"New",accepted:"Accepted",preparing:"Preparing",ready:"Ready",served:"Served",cancelled:"Cancelled",pending:"Pending"})[s]||s;}
function isMissingOptionalTable(error){
 const text=String(error?.message||"")+" "+String(error?.details||"");
 return error?.code==="42P01"||error?.code==="PGRST205"||/could not find the table .* in the schema cache|relation .* does not exist/i.test(text);
}
const load=window.serializePosRefresh?.(readWorkspace) || readWorkspace;
async function readWorkspace(){
 if(!client||!rid)throw new Error("Kitchen account service is unavailable.");
 // Tickets are the source of truth. Never let optional station-routing
 // configuration prevent the kitchen from receiving or displaying orders.
 const ticketResult=await client.from("kitchen_tickets")
  .select("id,ticket_number,status,station,received_at,restaurant_orders!inner(id,order_number,status,source,table_id,customer_name,notes,created_at,dining_tables(name),restaurant_order_items(id,menu_item_id,item_name,quantity,unit_price_paise,special_instructions,status,options))")
  .eq("restaurant_id",rid).in("status",["new","accepted","preparing"]).order("received_at",{ascending:true});
 if(ticketResult.error)throw ticketResult.error;
 const tickets=ticketResult.data||[];
 // Print each active KOT once on this kitchen workstation; the on-screen queue remains authoritative.
 await autoPrintNewKitchenTickets(tickets);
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
  return '<article class="ticket" data-ticket="'+t.id+'"><header><div><span class="eyebrow">KOT #'+t.ticket_number+'</span><h2>Order #'+o.order_number+'</h2><p>'+esc((o.source==="delivery"||o.order_type==="delivery")?"Delivery":o.source==="room_service"?"Hotel / Room Service":(o.order_type==="takeaway"||o.source==="takeaway")?"Takeaway":(o.order_type==="counter"||o.source==="counter")?"Counter":(o.dining_tables?.name||"Dine In"))+" · "+esc(t.station)+(delivery?" · "+esc((delivery.priority||"normal").toUpperCase())+" priority":"")+' · '+label(t.status)+'</p></div><time>'+new Date(t.received_at).toLocaleTimeString("en-IN",{hour:"2-digit",minute:"2-digit"})+'</time></header>'+(o.customer_name?'<p><b>Customer:</b> '+esc(o.customer_name)+'</p>':'')+(delivery?'<p><b>Delivery address:</b> '+esc(delivery.delivery_address?.address_line||'')+', '+esc(delivery.delivery_address?.area||'')+' '+esc(delivery.delivery_address?.postal_code||'')+'</p>':'')+(o.notes?'<p><b>Order notes:</b> '+esc(o.notes)+'</p>':'')+'<div class="ticket-items">'+items.map(i=>'<div class="ticket-item"><div><b>'+esc(i.item_name)+' × '+Number(i.quantity)+'</b><small>'+esc(i.special_instructions||"")+'</small><span class="item-state">'+label(i.status)+'</span></div><div class="item-actions">'+(i.status==="pending"?'<button data-item="'+i.id+'" data-status="preparing">Start</button>':"")+(i.status==="preparing"?'<button data-item="'+i.id+'" data-status="ready">Ready</button>':"")+(["pending","preparing"].includes(i.status)?'<button class="quiet" data-item="'+i.id+'" data-status="cancelled">Cancel</button>':"")+'</div></div>').join("")+'</div></article>';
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
 const printerButton=$("[data-kitchen-printer-connect]");
 if(printerButton)printerButton.onclick=()=>connectKitchenPrinter().catch(e=>message(e.message||"Could not connect kitchen printer.",true));
 if(kitchenPrinterName)message("Saved kitchen printer: "+kitchenPrinterName+". Connect it if QZ Tray is not already running.");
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
