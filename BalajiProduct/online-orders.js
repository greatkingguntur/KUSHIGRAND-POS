(()=>{"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const db=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const $=s=>root.querySelector(s),esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let restaurantId="",rows=[],channel=null,refreshing=false;
function message(value,bad=false){const e=$("[data-online-orders-message]");e.textContent=value;e.dataset.error=bad?"true":"false";}
function money(paise){const n=Number(paise||0);return Number.isFinite(n)?new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR",maximumFractionDigits:2}).format(n/100):"—";}
function render(){
 const q=$("[data-order-search]").value.trim().toLowerCase(),source=$("[data-order-channel]").value,status=$("[data-order-status]").value;
 const filtered=rows.filter(o=>(!source||o.channel===source)&&(!status||o.order_status===status)&&(!q||String(o.display_order_number||o.external_order_id||"").toLowerCase().includes(q)||String(o.customer_name||"").toLowerCase().includes(q)));
 const counts=["received","accepted","preparing","ready","completed"];
 for(const state of counts)$('[data-count="'+state+'"]').textContent=rows.filter(o=>o.order_status===state).length;
 const list=$("[data-online-order-list]");
 if(!filtered.length){list.innerHTML='<div class="empty">'+(rows.length?'No orders match these filters.':'No online orders have been received yet. Connect an approved partner to start receiving orders.')+'</div>';return;}
 list.innerHTML=filtered.map(o=>'<article class="order"><div><h3>'+esc(o.channel.toUpperCase())+' · '+esc(o.display_order_number||o.external_order_id)+'</h3><p>'+esc(o.customer_name||"Customer details not supplied")+' · '+esc(new Date(o.received_at).toLocaleString("en-IN"))+'</p><p><span class="pill">'+esc(o.order_status.replaceAll("_"," "))+'</span> <span class="pill">'+esc(o.payment_status.replaceAll("_"," "))+'</span></p></div><div class="order-total">'+money(o.total_paise)+'</div></article>').join("");
}
async function load(){
 if(refreshing)return;refreshing=true;
 try{
  if(!db)throw Error("Funtastik account services are unavailable.");
  restaurantId=root.dataset.restaurantId||"";
  if(!restaurantId){rows=[];render();message(root.dataset.membershipSelectionRequired==="true"?"Select one restaurant workspace before viewing its online orders.":"No active restaurant membership is linked to this account. Online orders require a restaurant workspace.");return;}
  const [orders,connections]=await Promise.all([
   db.from("online_orders").select("id,channel,external_order_id,display_order_number,order_status,payment_status,total_paise,customer_name,received_at").eq("restaurant_id",restaurantId).order("received_at",{ascending:false}).limit(100),
   db.from("online_channel_connections").select("channel,connection_status").eq("restaurant_id",restaurantId)
  ]);
  if(orders.error)throw orders.error;if(connections.error)throw connections.error;
  rows=orders.data||[];render();
  for(const platform of ["swiggy","zomato"]){const c=(connections.data||[]).find(x=>x.channel===platform);$('[data-channel-state="'+platform+'"]').textContent=c?c.connection_status.replaceAll("_"," "):"Not connected";}
  message("Showing the latest "+rows.length+" online orders. Live partner ingestion is enabled only after approved partner onboarding.");
  if(channel)await db.removeChannel(channel);
  channel=db.channel("online-orders-"+restaurantId).on("postgres_changes",{event:"*",schema:"public",table:"online_orders",filter:"restaurant_id=eq."+restaurantId},()=>load()).subscribe();
 }catch(e){message(e.message||"Unable to load online orders.",true);$("[data-online-order-list]").innerHTML='<div class="empty">Online order data could not be loaded. Check the database migration and restaurant access.</div>';}
 finally{refreshing=false;}
}
["input","change"].forEach(event=>{$("[data-order-search]").addEventListener(event,render);$("[data-order-channel]").addEventListener(event,render);$("[data-order-status]").addEventListener(event,render);});
$("[data-order-refresh]").addEventListener("click",()=>load());
document.addEventListener("funtastik:workspace-ready",()=>load(),{once:true});
window.addEventListener("beforeunload",()=>{if(channel&&db)db.removeChannel(channel);});
})();