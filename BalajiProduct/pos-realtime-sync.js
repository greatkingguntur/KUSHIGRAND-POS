(function(){
"use strict";
const root=document.querySelector("[data-pos-workspace]");
if(!root||!window.supabase?.createClient)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},rid=root.dataset.restaurantId||"";
if(!cfg.url||!cfg.anonKey||!rid)return;
const client=window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}});
const tables=["menu_categories","menu_items","menu_item_options","dining_tables","restaurant_orders","restaurant_order_items","kitchen_tickets","payment_transactions"];
let timer=null,channel=null;
function notify(table,event){
 window.dispatchEvent(new CustomEvent("funtastik:realtime-change",{detail:{table,event}}));
 if(timer)clearTimeout(timer);
 timer=setTimeout(()=>window.dispatchEvent(new CustomEvent("funtastik:workspace-refresh",{detail:{table,event}})),180);
}
function connect(){
 if(channel)client.removeChannel(channel);
 channel=client.channel("pos:"+rid);
 for(const table of tables){
  channel.on("postgres_changes",{event:"*",schema:"public",table,filter:"restaurant_id=eq."+rid},payload=>notify(table,payload.eventType));
 }
 channel.subscribe(status=>window.dispatchEvent(new CustomEvent("funtastik:realtime-status",{detail:{status}})));
}
connect();
document.addEventListener("visibilitychange",()=>{if(document.visibilityState==="visible"&&(!channel||channel.state!=="joined"))connect();});
window.addEventListener("beforeunload",()=>{if(channel)client.removeChannel(channel);});
})();