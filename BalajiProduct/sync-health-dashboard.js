(function(){
"use strict";
const root=document.querySelector("[data-sync-health]");
if(!root)return;
const $=s=>root.querySelector(s);
const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const date=v=>{if(!v)return "No successful sync recorded";const d=new Date(v);return Number.isNaN(d.getTime())?"—":d.toLocaleString("en-IN");};
let client=null,restaurantId=null,busy=false;
function say(message,error=false){const el=$("[data-sync-message]");el.textContent=message;el.dataset.kind=error?"error":"info";el.hidden=!message;}
async function load(){
 if(busy)return;busy=true;
 try{
  client=window.funtastikDashboardClient;restaurantId=window.funtastikActiveRestaurantId;
  if(!client||!restaurantId){say("Sync health is unavailable until the restaurant dashboard has loaded.",true);return;}
  const {data,error}=await client.rpc("get_enterprise_health_snapshot",{p_restaurant_id:restaurantId});
  if(error)throw error;
  const sync=data?.sync||{},devices=data?.devices||[];
  $("[data-sync-pending]").textContent=Number(sync.queued||0)+Number(sync.processing||0);
  $("[data-sync-failed]").textContent=Number(sync.failed||0)+Number(sync.partial||0);
  $("[data-sync-online]").textContent=Number(data?.device_summary?.online||0)+" / "+Number(data?.device_summary?.total||0);
  $("[data-sync-conflicts]").textContent=String(data?.open_conflicts||0);
  $("[data-sync-last-success]").textContent=date(data?.last_successful_sync_at);
  $("[data-sync-retry]").textContent=Number(sync.retry_due||0)+" due · "+Number(sync.retry_scheduled||0)+" scheduled";
  $("[data-sync-devices]").innerHTML=devices.length?devices.map(d=>'<div class="master-row"><span><strong>'+esc(d.display_name)+'</strong><small>'+esc(d.app_role)+' · '+esc(d.platform)+' · '+esc(d.app_version||"version unknown")+'</small></span><span>'+esc(d.connection_status)+'<small>Last seen: '+esc(date(d.last_seen_at))+'</small></span></div>').join(""):"No registered devices.";
  const result=await client.from("pos_offline_sync_conflicts").select("id,entity_type,entity_id,conflict_type,created_at,local_version,server_version").eq("restaurant_id",restaurantId).is("resolution",null).order("created_at",{ascending:false}).limit(50);
  if(result.error)throw result.error;
  const conflicts=result.data||[];
  $("[data-sync-conflict-list]").innerHTML=conflicts.length?conflicts.map(c=>'<div class="master-row" data-conflict="'+esc(c.id)+'"><span><strong>'+esc(c.entity_type)+' · '+esc(c.entity_id)+'</strong><small>'+esc(c.conflict_type)+' · local v'+esc(c.local_version??"—")+' / server v'+esc(c.server_version??"—")+' · '+esc(date(c.created_at))+'</small></span><span><button type="button" data-resolve="keep_server">Keep server</button> <button type="button" data-resolve="discard_local">Discard local</button></span></div>').join(""):"No unresolved conflicts.";
  say("");
 }catch(error){console.error("Sync health load failed",error);say(error.message||"Could not load synchronization health.",true);}
 finally{busy=false;}
}
root.addEventListener("click",async event=>{
 const button=event.target.closest("[data-resolve]");
 if(!button)return;
 const row=button.closest("[data-conflict]");if(!row||!client)return;
 const resolution=button.dataset.resolve;
 const reason=window.prompt("Enter why this conflict decision is appropriate (required):");
 if(reason===null)return;
 if(!reason.trim()){say("A resolution reason is required.",true);return;}
 button.disabled=true;
 try{
  const {data,error}=await client.rpc("resolve_offline_sync_conflict",{p_conflict_id:row.dataset.conflict,p_resolution:resolution,p_reason:reason.trim()});
  if(error)throw error;
  if(data!==true){say("This conflict was already resolved. Refreshing the list.");}
  else say("Conflict decision saved and audit logged.");
  await load();
 }catch(error){button.disabled=false;say(error.message||"Could not resolve this conflict.",true);}
});
$("[data-sync-refresh]")?.addEventListener("click",load);
window.addEventListener("funtastik:workspace-refresh",load);
const observer=new MutationObserver(()=>{if(window.funtastikActiveRestaurantId&&!restaurantId)load();});
observer.observe(document.querySelector("[data-dashboard]")||root,{childList:true,subtree:true});
setTimeout(load,0);
})();
