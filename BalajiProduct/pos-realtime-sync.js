(function(){
"use strict";
// Serialize manual, polling and realtime refreshes for each workspace.
window.serializePosRefresh=function(read){
 let pending=null,queued=false;
 return function(){
  queued=true;
  if(!pending)pending=Promise.resolve().then(async()=>{
   try{while(queued){queued=false;await read();}}
   finally{pending=null;}
  });
  return pending;
 };
};
const root=document.querySelector("[data-pos-workspace]");
if(!root||!window.supabase?.createClient)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
if(!cfg.url||!cfg.anonKey)return;
const client=window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}});
const tables=["menu_categories","menu_items","menu_item_options","dining_tables","restaurant_orders","restaurant_order_items","kitchen_tickets","kitchen_ticket_items","payment_transactions","web_pos_restaurant_profiles"];
let rid="",timer=null,channel=null,starting=false;
function notify(table,event){
 window.dispatchEvent(new CustomEvent("funtastik:realtime-change",{detail:{table,event}}));
 if(timer)clearTimeout(timer);
 timer=setTimeout(()=>window.dispatchEvent(new CustomEvent("funtastik:workspace-refresh",{detail:{table,event}})),180);
}
function connect(){
 const nextRid=root.dataset.restaurantId||"";
 if(!nextRid||starting||nextRid===rid&&channel&&channel.state==="joined")return;
 starting=true;rid=nextRid;
 if(channel)client.removeChannel(channel);
 channel=client.channel("pos:"+rid);
 for(const table of tables){
  channel.on("postgres_changes",{event:"*",schema:"public",table,filter:"restaurant_id=eq."+rid},payload=>notify(table,payload.eventType));
 }
 const subscribed=channel;
 channel.subscribe(status=>{
  if(channel!==subscribed)return;
  if(status==="SUBSCRIBED")notify("workspace","reconnected");
  starting=false;
  window.dispatchEvent(new CustomEvent("funtastik:realtime-status",{detail:{status}}));
  if(status==="CHANNEL_ERROR"||status==="TIMED_OUT")channel=null;
 });
}
connect();
document.addEventListener("funtastik:workspace-ready",connect);
document.addEventListener("visibilitychange",()=>{if(document.visibilityState==="visible"&&(!channel||channel.state!=="joined"))connect();});
window.addEventListener("beforeunload",()=>{if(channel)client.removeChannel(channel);});
})();