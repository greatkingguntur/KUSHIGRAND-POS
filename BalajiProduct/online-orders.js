(()=>{"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const db=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const $=s=>root.querySelector(s),esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let restaurantId="",rows=[],handoffs=[],channel=null,refreshing=false;
function message(value,bad=false){const e=$("[data-online-orders-message]");e.textContent=value;e.dataset.error=bad?"true":"false";}
function money(paise){const n=Number(paise||0);return Number.isFinite(n)?new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:2}).format(n/100):"—";}
function render(){
 const q=$("[data-order-search]").value.trim().toLowerCase(),source=$("[data-order-channel]").value,status=$("[data-order-status]").value;
 const filtered=rows.filter(o=>(!source||o.channel===source)&&(!status||o.order_status===status)&&(!q||String(o.display_order_number||o.external_order_id||"").toLowerCase().includes(q)||String(o.customer_name||"").toLowerCase().includes(q)));
 const counts=["received","accepted","preparing","ready","completed"];
 for(const state of counts)$('[data-count="'+state+'"]').textContent=rows.filter(o=>o.order_status===state).length;
 const list=$("[data-online-order-list]");
 if(!filtered.length){list.innerHTML='<div class="empty">'+(rows.length?'No orders match these filters.':'No online orders have been received yet. Connect an approved partner to start receiving orders.')+'</div>';return;}
 list.innerHTML=filtered.map(o=>{const handoff=handoffs.find(h=>h.online_order_id===o.id);const canSend=["owner","manager","cashier"].includes(root.dataset.membershipRole)&&["received","accepted"].includes(o.order_status);const actions={received:[["accepted","Accept"],["rejected","Reject"],["cancelled","Cancel"]],accepted:[["preparing","Start preparing"],["cancelled","Cancel"]],preparing:[["ready","Mark ready"],["cancelled","Cancel"]],ready:[["picked_up","Mark picked up"],["cancelled","Cancel"]],picked_up:[["completed","Mark completed"]]};const statusActions=canSend||["owner","manager","cashier"].includes(root.dataset.membershipRole)?(actions[o.order_status]||[]).map(([target,label])=>'<button type="button" data-change-status="'+esc(o.id)+'" data-target-status="'+esc(target)+'">'+esc(label)+'</button>').join(""):"";return '<article class="order"><div><h3>'+esc(o.channel.toUpperCase())+' · '+esc(o.display_order_number||o.external_order_id)+'</h3><p>'+esc(o.customer_name||"Customer details not supplied")+' · '+esc(new Date(o.received_at).toLocaleString("en-IN"))+'</p><p><span class="pill">'+esc(o.order_status.replaceAll("_"," "))+'</span> <span class="pill">'+esc(o.payment_status.replaceAll("_"," "))+'</span>'+(handoff?' <span class="pill">Kitchen: '+esc(handoff.handoff_status)+'</span>':'')+'</p><button type="button" data-view-order="'+esc(o.id)+'">View order details</button>'+(handoff?'<p class="muted">Sent to Kitchen POS</p>':(canSend?'<button type="button" data-send-kitchen="'+esc(o.id)+'">Send to Kitchen</button>':''))+statusActions+'</div><div class="order-total">'+money(o.total_paise)+'</div></article>';}).join("");
}
async function load(){
 if(refreshing)return;refreshing=true;
 try{
  if(!db)throw Error("Funtastik account services are unavailable.");
  restaurantId=root.dataset.restaurantId||"";
  if(!restaurantId){rows=[];render();message(root.dataset.membershipSelectionRequired==="true"?"Select one restaurant workspace before viewing its online orders.":"No active restaurant membership is linked to this account. Online orders require a restaurant workspace.");return;}
  const [orders,connections,handedOff]=await Promise.all([
   db.from("online_orders").select("id,channel,external_order_id,display_order_number,order_status,payment_status,total_paise,customer_name,received_at").eq("restaurant_id",restaurantId).order("received_at",{ascending:false}).limit(100),
   db.from("online_channel_connections").select("channel,connection_status").eq("restaurant_id",restaurantId),
   db.from("online_order_kitchen_handoffs").select("online_order_id,restaurant_order_id,handoff_status").eq("restaurant_id",restaurantId)
  ]);
  if(orders.error)throw orders.error;if(connections.error)throw connections.error;if(handedOff.error)throw handedOff.error;
  rows=orders.data||[];handoffs=handedOff.data||[];render();
  for(const platform of ["swiggy","zomato"]){const c=(connections.data||[]).find(x=>x.channel===platform);$('[data-channel-state="'+platform+'"]').textContent=c?c.connection_status.replaceAll("_"," "):"Not connected";}
  message("Showing the latest "+rows.length+" online orders. Live partner ingestion is enabled only after approved partner onboarding.");
  if(channel)await db.removeChannel(channel);
  channel=db.channel("online-orders-"+restaurantId)
   .on("postgres_changes",{event:"*",schema:"public",table:"online_orders",filter:"restaurant_id=eq."+restaurantId},()=>load())
   .on("postgres_changes",{event:"*",schema:"public",table:"online_order_kitchen_handoffs",filter:"restaurant_id=eq."+restaurantId},()=>load())
   .subscribe();
 }catch(e){message(e.message||"Unable to load online orders.",true);$("[data-online-order-list]").innerHTML='<div class="empty">Online order data could not be loaded. Check the database migration and restaurant access.</div>';}
 finally{refreshing=false;}
}
["input","change"].forEach(event=>{$("[data-order-search]").addEventListener(event,render);$("[data-order-channel]").addEventListener(event,render);$("[data-order-status]").addEventListener(event,render);});
$("[data-order-refresh]").addEventListener("click",()=>load());
$("[data-online-order-list]").addEventListener("click",async event=>{
 const button=event.target.closest("[data-send-kitchen]");if(!button)return;
 const orderId=button.dataset.sendKitchen;
 if(!restaurantId||!orderId||button.disabled)return;
 button.disabled=true;button.textContent="Sending…";
 try{
  const {data,error}=await db.rpc("handoff_online_order_to_kitchen",{p_restaurant_id:restaurantId,p_online_order_id:orderId});
  if(error)throw error;
  await load();
  message("Order sent to the local Kitchen POS queue. Marketplace acceptance/status has not been changed.");
 }catch(error){message(error.message||"Unable to send this order to the kitchen.",true);button.disabled=false;button.textContent="Send to Kitchen";}
});
$("[data-online-order-list]").addEventListener("click",async event=>{
 const button=event.target.closest("[data-change-status]");if(!button)return;
 if(!["owner","manager","cashier"].includes(root.dataset.membershipRole)){message("Only authorized restaurant staff can change marketplace order status.",true);return;}
 const orderId=button.dataset.changeStatus,target=button.dataset.targetStatus;
 if(!restaurantId||!orderId||!target||button.disabled)return;
 button.disabled=true;button.textContent="Queueing…";
 try{
  const {data,error}=await db.rpc("request_online_order_status",{p_restaurant_id:restaurantId,p_order_id:orderId,p_target_status:target});
  if(error)throw error;
  message("Status command queued. The displayed marketplace status will change only after the approved partner adapter confirms delivery.");
 }catch(error){message(error.message||"Unable to queue this status command.",true);button.disabled=false;button.textContent="Retry";}
});
const detailsDialog=$("[data-order-details]");
const detailsContent=$("[data-order-details-content]");
$("[data-order-details-close]").addEventListener("click",()=>detailsDialog.close());
$("[data-online-order-list]").addEventListener("click",async event=>{
 const button=event.target.closest("[data-view-order]");if(!button)return;
 const order=rows.find(row=>row.id===button.dataset.viewOrder);if(!order)return;
 detailsContent.innerHTML='<p>Loading order items…</p>';detailsDialog.showModal();
 try{
  const {data,error}=await db.from("online_order_items").select("item_name,quantity,unit_price_paise,total_price_paise,customizations,notes").eq("restaurant_id",restaurantId).eq("order_id",order.id).order("created_at");
  if(error)throw error;
  const items=data||[];
  detailsContent.innerHTML='<div class="detail-summary"><p><strong>'+esc(order.channel.toUpperCase())+' · '+esc(order.display_order_number||order.external_order_id)+'</strong></p><p>'+esc(order.customer_name||"Customer details not supplied")+' · '+esc(order.order_status.replaceAll("_"," "))+'</p><p>Total: <strong>'+money(order.total_paise)+'</strong></p></div><h3>Items ('+items.length+')</h3>'+(items.length?'<div class="detail-items">'+items.map(item=>'<article class="detail-item"><div><strong>'+esc(item.item_name)+'</strong><p>Qty '+esc(item.quantity)+' · '+money(item.unit_price_paise)+' each</p>'+(item.customizations&&item.customizations.length?'<p>'+esc(JSON.stringify(item.customizations))+'</p>':'')+(item.notes?'<p>Note: '+esc(item.notes)+'</p>':'')+'</div><strong>'+money(item.total_price_paise)+'</strong></article>').join("")+'</div>':'<p class="muted">No item details were supplied for this order.</p>');

  const {data:events,error:eventError}=await db.from("online_order_events")
   .select("event_type,direction,processing_status,error_code,error_message,occurred_at,created_at")
   .eq("restaurant_id",restaurantId).eq("order_id",order.id)
   .order("created_at",{ascending:false}).limit(50);
  if(eventError)throw eventError;
  const history=events||[];
  detailsContent.insertAdjacentHTML("beforeend",'<section class="detail-history"><h3>Order activity</h3>'+(history.length?'<ol>'+history.map(item=>'<li><strong>'+esc(item.event_type.replaceAll("_"," "))+'</strong><span> · '+esc(item.direction)+' · '+esc(item.processing_status.replaceAll("_"," "))+'</span><small>'+esc(new Date(item.occurred_at||item.created_at).toLocaleString("en-IN"))+'</small>'+(item.error_code?'<p class="muted">'+esc(item.error_code)+(item.error_message?' · '+esc(item.error_message):'')+'</p>':'')+'</li>').join("")+'</ol>':'<p class="muted">No activity events recorded for this order yet.</p>')+'</section>');
 }catch(error){detailsContent.textContent=error.message||"Unable to load order details.";}
});

async function loadSetup(){
 if(!restaurantId)return;
 const [cr,mr,items,availability,storeAvailability,capabilityResult]=await Promise.all([
  db.from("online_channel_connections").select("id,channel,external_outlet_id,display_name,connection_status").eq("restaurant_id",restaurantId).order("created_at",{ascending:false}),
  db.from("online_menu_mappings").select("id,channel,external_item_id,external_variant_id,menu_item_id,mapping_status,menu_items(name)").eq("restaurant_id",restaurantId).order("created_at",{ascending:false}),
  db.from("menu_items").select("id,name").eq("restaurant_id",restaurantId).order("name"),
  db.from("online_menu_availability").select("mapping_id,desired_available,confirmed_available,sync_status,last_error_code").eq("restaurant_id",restaurantId),
  db.from("online_store_availability").select("connection_id,desired_available,confirmed_available,sync_status,last_error_code").eq("restaurant_id",restaurantId),
  db.from("online_channel_capabilities").select("connection_id,receives_orders,accepts_orders,updates_order_status,updates_item_availability,updates_store_availability,provides_settlements,provides_rider_updates,verified_at").eq("restaurant_id",restaurantId)
 ]);
 for(const r of [cr,mr,items,availability,storeAvailability,capabilityResult])if(r.error)throw r.error;
 const connections=cr.data||[],menu=items.data||[],availabilityRows=availability.data||[];
 const storeStates=storeAvailability.data||[];
 $("[data-store-availability]").innerHTML=connections.map(c=>{const s=storeStates.find(x=>x.connection_id===c.id);const state=s?(s.sync_status.replaceAll("_"," ")+" · confirmed "+(s.confirmed_available===null?"unknown":s.confirmed_available?"open":"closed")+" · desired "+(s.desired_available?"open":"closed")):"Not configured";const controls=["owner","manager"].includes(root.dataset.membershipRole)&&c.connection_status==="active"?'<button type="button" data-set-store-availability="'+esc(c.id)+'" data-availability="true">Open outlet</button><button type="button" data-set-store-availability="'+esc(c.id)+'" data-availability="false">Pause outlet</button>':"";return '<tr><td>'+esc(c.channel)+'</td><td>'+esc(c.display_name||c.external_outlet_id)+'</td><td>'+esc(c.connection_status)+'</td><td>'+esc(state)+(s&&s.last_error_code?' · '+esc(s.last_error_code):'')+'</td><td>'+controls+'</td></tr>';}).join("")||'<tr><td colspan="5">No outlets registered.</td></tr>';
 const capabilityRows=capabilityResult.data||[];
 $("[data-channel-connections]").innerHTML=connections.map(c=>{const cap=capabilityRows.find(x=>x.connection_id===c.id);const supported=cap?["receives_orders","accepts_orders","updates_order_status","updates_item_availability","updates_store_availability","provides_settlements","provides_rider_updates"].filter(k=>cap[k]).map(k=>k.replaceAll("_"," ")).join(", "):"Not verified";const action=["owner","manager"].includes(root.dataset.membershipRole)&&c.connection_status!=="disconnected"?'<button type="button" data-disconnect-channel="'+esc(c.id)+'">Disconnect</button>':"";return '<tr><td>'+esc(c.channel)+'</td><td>'+esc(c.display_name||c.external_outlet_id)+'</td><td>'+esc(c.connection_status)+'</td><td>'+esc(supported)+'</td><td>'+action+'</td></tr>';}).join("")||'<tr><td colspan="4">No outlets registered.</td></tr>';
 $("[data-menu-mappings]").innerHTML=(mr.data||[]).map(m=>{const a=availabilityRows.find(x=>x.mapping_id===m.id);const state=a?(a.sync_status.replaceAll("_"," ")+' · confirmed '+(a.confirmed_available===null?'unknown':a.confirmed_available?'available':'unavailable')+' · desired '+(a.desired_available?'available':'unavailable')):'Not configured';const controls=["owner","manager"].includes(root.dataset.membershipRole)?'<button type="button" data-set-availability="'+esc(m.id)+'" data-availability="true">Set available</button><button type="button" data-set-availability="'+esc(m.id)+'" data-availability="false">Set unavailable</button>':'';return '<tr><td>'+esc(m.channel)+'</td><td>'+esc(m.external_item_id)+'</td><td>'+esc(m.external_variant_id||"—")+'</td><td>'+esc(m.menu_items?.name||"Menu item")+'</td><td>'+esc(m.mapping_status)+'</td><td>'+esc(state)+(a&&a.last_error_code?' · '+esc(a.last_error_code):'')+'</td><td>'+controls+'</td></tr>';}).join("")||'<tr><td colspan="7">No menu mappings created.</td></tr>';
 $("[data-mapping-connection]").innerHTML='<option value="">Select outlet</option>'+connections.map(c=>'<option value="'+esc(c.id)+'">'+esc(c.channel+" · "+(c.display_name||c.external_outlet_id))+'</option>').join("");
 $("[data-local-menu-item]").innerHTML='<option value="">Select menu item</option>'+menu.map(i=>'<option value="'+esc(i.id)+'">'+esc(i.name)+'</option>').join("");
}
async function loadSettlementReconciliation(){
 const panel=$("[data-settlement-panel]");
 if(!panel)return;
 if(!["owner","manager"].includes(root.dataset.membershipRole)){
  panel.hidden=true;return;
 }
 panel.hidden=false;
 const body=$("[data-settlement-lines]");
 body.innerHTML='<tr><td colspan="8">Loading settlement records…</td></tr>';
 try{
  const {data:batches,error}=await db.from("online_settlement_batches")
   .select("id,channel,external_settlement_id,period_start,period_end,batch_status,reported_line_count,received_at")
   .eq("restaurant_id",restaurantId).order("received_at",{ascending:false}).limit(20);
  if(error)throw error;
  const list=batches||[];
  if(!list.length){
   $("[data-settlement-batches]").innerHTML='<p class="muted">No settlement statements have been imported yet. They appear after the approved partner provides settlement data.</p>';
   body.innerHTML='<tr><td colspan="8">No settlement lines to review.</td></tr>';return;
  }
  $("[data-settlement-batches]").innerHTML=list.map(b=>'<article class="metric settlement-batch"><strong>'+esc(b.channel.toUpperCase())+' · '+esc(b.external_settlement_id)+'</strong><span>'+esc(b.batch_status.replaceAll("_"," "))+' · '+esc(b.reported_line_count)+' lines</span><small>'+esc(b.period_start?new Date(b.period_start).toLocaleDateString("en-IN"):"Period not supplied")+' – '+esc(b.period_end?new Date(b.period_end).toLocaleDateString("en-IN"):"")+'</small></article>').join("");
  const ids=list.map(b=>b.id);
  const {data:lines,error:lineError}=await db.from("online_settlement_lines")
   .select("id,batch_id,channel,external_line_id,external_order_id,reported_order_amount_paise,commission_paise,tax_withheld_paise,restaurant_discount_paise,other_adjustment_paise,net_payout_paise,line_status,amount_variance_paise")
   .eq("restaurant_id",restaurantId).in("batch_id",ids).order("created_at",{ascending:false}).limit(100);
  if(lineError)throw lineError;
  const values=lines||[];
  if(!values.length){body.innerHTML='<tr><td colspan="8">No settlement lines in the latest batches.</td></tr>';return;}
  body.innerHTML=values.map(line=>'<tr><td>'+esc(line.channel.toUpperCase())+'</td><td>'+esc(line.external_order_id||"Unmatched")+'</td><td>'+money(line.reported_order_amount_paise)+'</td><td>'+money(line.commission_paise)+'</td><td>'+money(line.tax_withheld_paise)+'</td><td>'+money(line.net_payout_paise)+'</td><td>'+esc(line.line_status.replaceAll("_"," "))+'</td><td>'+ (line.amount_variance_paise===null?"—":money(line.amount_variance_paise))+'</td></tr>').join("");
 }catch(error){
  body.innerHTML='<tr><td colspan="8">Unable to load settlement reconciliation. '+esc(error.message||"Check database access and migrations.")+'</td></tr>';
 }
}

async function loadOutboxOperations(){
 const panel=$("[data-outbox-panel]");
 if(!panel)return;
 if(!["owner","manager"].includes(root.dataset.membershipRole)){panel.hidden=true;return;}
 panel.hidden=false;
 const body=$("[data-outbox-rows]");
 body.innerHTML='<tr><td colspan="6">Loading outbound commands…</td></tr>';
 try{
  const {data,error}=await db.from("online_order_outbox")
   .select("id,order_id,channel,action,delivery_status,attempt_count,next_attempt_at,last_error_code,created_at,updated_at")
   .eq("restaurant_id",restaurantId).order("created_at",{ascending:false}).limit(100);
  if(error)throw error;
  const items=data||[];
  const counts={pending:0,processing:0,retrying:0,dead_letter:0,delivered:0};
  items.forEach(x=>{if(Object.prototype.hasOwnProperty.call(counts,x.delivery_status))counts[x.delivery_status]++;});
  for(const key of Object.keys(counts)){const node=$('[data-outbox-count="'+key+'"]');if(node)node.textContent=counts[key];}
  if(!items.length){body.innerHTML='<tr><td colspan="6">No outbound commands have been queued.</td></tr>';return;}
  body.innerHTML=items.map(x=>'<tr><td>'+esc(x.channel.toUpperCase())+'</td><td>'+esc(x.action.replaceAll("_"," "))+'</td><td>'+esc(x.order_id||"Store/menu command")+'</td><td>'+esc(x.delivery_status.replaceAll("_"," "))+'</td><td>'+esc(x.attempt_count)+'</td><td>'+esc(x.last_error_code||"—")+'</td></tr>').join("");
 }catch(error){body.innerHTML='<tr><td colspan="6">Unable to load outbound command status. '+esc(error.message||"Check database access.")+'</td></tr>';}
}

function setupMessage(s,bad=false){const e=$("[data-setup-message]");e.textContent=s;e.hidden=!s;e.dataset.error=bad?"true":"false";}

$("[data-store-availability]").addEventListener("click",async event=>{
 const button=event.target.closest("[data-set-store-availability]");if(!button)return;
 if(!["owner","manager"].includes(root.dataset.membershipRole)){setupMessage("Only restaurant owners and managers can change marketplace outlet availability.",true);return;}
 const connectionId=button.dataset.setStoreAvailability,desired=button.dataset.availability==="true";
 if(!connectionId||button.disabled)return;
 button.disabled=true;button.textContent="Queueing…";
 try{
  const {data,error}=await db.rpc("request_online_store_availability",{p_restaurant_id:restaurantId,p_connection_id:connectionId,p_desired_available:desired});
  if(error)throw error;
  setupMessage(data?"Outlet availability command queued. Confirmed marketplace state changes only after partner delivery succeeds.":"This outlet already has the requested confirmed state.");
  await loadSetup();
 }catch(error){setupMessage(error.message||"Unable to queue outlet availability.",true);button.disabled=false;button.textContent=desired?"Open outlet":"Pause outlet";}
});


$("[data-channel-connections]").addEventListener("click",async event=>{
 const button=event.target.closest("[data-disconnect-channel]");if(!button)return;
 if(!["owner","manager"].includes(root.dataset.membershipRole)){setupMessage("Only restaurant owners and managers can disconnect an outlet.",true);return;}
 const connectionId=button.dataset.disconnectChannel;if(!connectionId||button.disabled)return;
 if(!window.confirm("Disconnect this marketplace outlet? Pending partner commands will no longer be leased."))return;
 button.disabled=true;button.textContent="Disconnecting…";
 try{
  const {error}=await db.rpc("disconnect_online_channel_connection",{p_restaurant_id:restaurantId,p_connection_id:connectionId});
  if(error)throw error;
  setupMessage("Marketplace outlet disconnected. A trusted partner verification is required before it can be reactivated.");
  await loadSetup();
 }catch(error){setupMessage(error.message||"Unable to disconnect marketplace outlet.",true);button.disabled=false;button.textContent="Disconnect";}
});

$("[data-menu-mappings]").addEventListener("click",async event=>{
 const button=event.target.closest("[data-set-availability]");if(!button)return;
 if(!["owner","manager"].includes(root.dataset.membershipRole)){setupMessage("Only restaurant owners and managers can change marketplace availability.",true);return;}
 const mappingId=button.dataset.setAvailability,desired=button.dataset.availability==="true";
 if(!mappingId||button.disabled)return;
 button.disabled=true;button.textContent="Queueing…";
 try{
  const {data,error}=await db.rpc("request_online_menu_availability",{p_restaurant_id:restaurantId,p_mapping_id:mappingId,p_desired_available:desired});
  if(error)throw error;
  setupMessage(data?"Availability command queued. Confirmed marketplace availability changes only after the approved partner adapter reports success.":"This item already has the requested confirmed availability.");
  await loadSetup();
 }catch(error){setupMessage(error.message||"Unable to queue marketplace availability.",true);button.disabled=false;button.textContent=desired?"Set available":"Set unavailable";}
});
$("[data-channel-connection-form]").addEventListener("submit",async e=>{
 e.preventDefault();try{
  if(!["owner","manager"].includes(root.dataset.membershipRole))throw Error("Only restaurant owners and managers can register channel outlets.");
  const f=new FormData(e.currentTarget),channel=f.get("channel"),external=String(f.get("external_outlet_id")||"").trim();
  if(!external)throw Error("Enter the exact external outlet ID supplied by the approved partner.");
  const {error}=await db.from("online_channel_connections").insert({restaurant_id:restaurantId,provider:f.get("provider"),channel,external_outlet_id:external,display_name:String(f.get("display_name")||"").trim()||null,connection_status:"pending"});
  if(error)throw error;e.currentTarget.reset();setupMessage("Outlet saved as pending. Live integration remains disabled until partner credentials and outlet verification are configured.");await loadSetup();
 }catch(x){setupMessage(x.message,true);}
});
$("[data-menu-mapping-form]").addEventListener("submit",async e=>{
 e.preventDefault();try{
  if(!["owner","manager"].includes(root.dataset.membershipRole))throw Error("Only restaurant owners and managers can edit marketplace menu mappings.");
  const f=new FormData(e.currentTarget),connection=String(f.get("connection_id")||""),local=String(f.get("menu_item_id")||""),external=String(f.get("external_item_id")||"").trim(),variant=String(f.get("external_variant_id")||"").trim();
  if(!connection||!local||!external)throw Error("Select an outlet and Funtastik menu item, then enter the external item ID.");
  const selected=($("[data-mapping-connection]").selectedOptions[0]?.textContent||"").split(" · ")[0];
  const {error}=await db.from("online_menu_mappings").insert({restaurant_id:restaurantId,connection_id:connection,channel:selected,external_item_id:external,external_variant_id:variant,menu_item_id:local,mapping_status:"active"});
  if(error)throw error;e.currentTarget.reset();setupMessage("Menu mapping saved.");await loadSetup();
 }catch(x){setupMessage(x.message,true);}
});
$("[data-settlement-refresh]").addEventListener("click",loadSettlementReconciliation);
document.addEventListener("funtastik:workspace-ready",()=>load().then(loadSetup).then(loadSettlementReconciliation).then(loadOutboxOperations),{once:true});
$("[data-outbox-refresh]").addEventListener("click",loadOutboxOperations);
window.addEventListener("beforeunload",()=>{if(channel&&db)db.removeChannel(channel);});
})();