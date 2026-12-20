(()=>{"use strict";
const root=document.querySelector('[data-pos-workspace="delivery"]');
if(!root||!window.supabase?.createClient)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
if(!cfg.url||!cfg.anonKey)return;
const db=window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
const $=s=>root.querySelector(s),esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let restaurantId="",role="",connections=[];
const box=$("[data-integration-console]");if(!box)return;
const say=(s,bad=false)=>{const n=$("[data-engine-message]");n.textContent=s;n.dataset.error=bad?"true":"false";};
const time=v=>v?new Date(v).toLocaleString("en-IN"):"—";
async function invoke(body){const {data,error}=await db.functions.invoke("integration-engine-admin",{body:{restaurant_id:restaurantId,...body}});if(error)throw error;if(data?.error)throw Error(data.error);return data;}
async function load(){
 restaurantId=root.dataset.restaurantId||"";role=root.dataset.membershipRole||"";
 if(!restaurantId){say("Select a restaurant workspace to manage delivery integrations.",true);return;}
 if(!["owner","manager"].includes(role)){box.hidden=true;return;}
 box.hidden=false;
 try{
  const [cs,ins,outs,logs,health]=await Promise.all([
   db.from("integration_engine_connections").select("id,connection_id,provider_key,connection_status,last_success_at,last_error,updated_at").eq("tenant_kind","restaurant").eq("tenant_id",restaurantId).order("updated_at",{ascending:false}),
   db.from("integration_engine_inbox").select("id,provider_key,event_type,status,attempts,last_error,received_at,connection_ref").eq("tenant_kind","restaurant").eq("tenant_id",restaurantId).order("received_at",{ascending:false}).limit(50),
   db.from("integration_engine_outbox").select("id,event_type,status,attempts,last_error,created_at,connection_ref").eq("tenant_kind","restaurant").eq("tenant_id",restaurantId).order("created_at",{ascending:false}).limit(50),
   db.from("integration_engine_activity_logs").select("event_type,status,message,created_at").eq("tenant_kind","restaurant").eq("tenant_id",restaurantId).order("created_at",{ascending:false}).limit(20),
   db.rpc("production_health_snapshot",{p_restaurant_id:restaurantId,p_hours:24})
  ]);
  for(const r of [cs,ins,outs,logs])if(r.error)throw r.error;
  if(health.error)throw health.error;
  const snapshot=health.data||{},diagnostics=snapshot.diagnostics||{},system=snapshot.integrations||{};
  const healthNode=$("[data-production-health]");
  if(healthNode)healthNode.innerHTML='<div class="metrics"><div class="metric"><strong>'+esc(diagnostics.total||0)+'</strong><span>Diagnostics · 24h</span></div><div class="metric"><strong>'+esc(diagnostics.errors||0)+'</strong><span>Errors / fatal</span></div><div class="metric"><strong>'+esc(system.failed_connections||0)+'</strong><span>Failed connections</span></div><div class="metric"><strong>'+esc(system.inbox_dead_letter||0)+'</strong><span>Inbox dead letters</span></div><div class="metric"><strong>'+esc(system.outbox_dead_letter||0)+'</strong><span>Outbox dead letters</span></div><div class="metric"><strong>'+esc(system.open_circuits||0)+'</strong><span>Open circuit breakers</span></div></div><p class="muted">Updated '+time(snapshot.generated_at)+'. Database/storage and Edge Function platform metrics, plus alert delivery, are configured separately in Supabase project monitoring.</p>';
  connections=cs.data||[];
  const incoming=ins.data||[],outgoing=outs.data||[];
  $("[data-engine-connections]").innerHTML=connections.map(c=>'<tr><td>'+esc(c.provider_key)+'</td><td>'+esc(c.connection_status)+'</td><td>'+time(c.last_success_at)+'</td><td>'+esc(c.last_error||"—")+'</td><td><button type="button" data-engine-health="'+esc(c.connection_id)+'">Refresh</button></td></tr>').join("")||'<tr><td colspan="5">No shared delivery connections registered.</td></tr>';
  $("[data-engine-queue-summary]").innerHTML='<tr><th>Inbox</th><td>'+incoming.length+'</td><td>'+incoming.filter(x=>x.status==="dead_letter").length+' dead letters</td></tr><tr><th>Outbox</th><td>'+outgoing.length+'</td><td>'+outgoing.filter(x=>x.status==="dead_letter").length+' dead letters</td></tr>';
  const rows=[...incoming.map(x=>({...x,queue:"inbox",created_at:x.received_at})),...outgoing.map(x=>({...x,queue:"outbox",created_at:x.created_at}))].sort((a,b)=>new Date(b.created_at)-new Date(a.created_at)).slice(0,40);
  $("[data-engine-events]").innerHTML=rows.map(x=>'<tr><td>'+esc(x.queue)+'</td><td>'+esc(x.provider_key||"—")+'</td><td>'+esc(x.event_type)+'</td><td>'+esc(x.status)+'</td><td>'+esc(x.attempts)+'</td><td>'+esc(x.last_error||"—")+'</td><td>'+time(x.created_at)+'</td><td>'+(x.status==="dead_letter"?'<button type="button" data-replay="'+esc(x.id)+'" data-queue="'+x.queue+'">Requeue</button>':"")+'</td></tr>').join("")||'<tr><td colspan="8">No integration events recorded.</td></tr>';
  $("[data-engine-activity]").innerHTML=(logs.data||[]).map(x=>'<tr><td>'+time(x.created_at)+'</td><td>'+esc(x.event_type)+'</td><td>'+esc(x.status)+'</td><td>'+esc(x.message)+'</td></tr>').join("")||'<tr><td colspan="4">No activity yet.</td></tr>';
  say("Shared engine loaded. Swiggy/Zomato live mode remains partner-authorization gated.");
 }catch(e){say(e.message||"Unable to load integration engine.",true);}
}
$("[data-engine-credential-form]")?.addEventListener("submit",async e=>{
 e.preventDefault();if(!["owner","manager"].includes(role))return;
 const f=e.currentTarget,v=Object.fromEntries(new FormData(f)),b=f.querySelector("button[type=submit]");
 if(v.partner_client_secret.length<8||v.webhook_secret.length<8){say("Enter the partner-issued client secret and webhook signing secret.",true);return;}
 b.disabled=true;
 try{
  const result=await invoke({action:"save_connection",provider:v.provider,external_outlet_reference:v.external_outlet_reference.trim(),credentials:{partner_client_id:v.partner_client_id.trim(),partner_client_secret:v.partner_client_secret,webhook_secret:v.webhook_secret}});
  f.reset();await load();say(result.message||"Credentials encrypted and connection saved as pending.");
 }catch(x){say(x.message||"Unable to save partner credentials.",true);}finally{b.disabled=false;}
});
box.addEventListener("click",async e=>{
 const replay=e.target.closest("[data-replay]");
 if(replay){replay.disabled=true;try{const {data,error}=await db.rpc("integration_engine_retry_delivery_event",{p_restaurant_id:restaurantId,p_event_id:replay.dataset.replay,p_queue:replay.dataset.queue});if(error)throw error;await load();say("Dead-letter event requeued and audit logged. Check the event result after the worker processes it.");}catch(x){say(x.message||"Unable to requeue event.",true);replay.disabled=false;}return;}
 const health=e.target.closest("[data-engine-health]");
 if(health){try{const result=await invoke({action:"health",connection_id:health.dataset.engineHealth});say(result.message||"Connection health refreshed.");await load();}catch(x){say(x.message||"Unable to refresh connection.",true);}}
});
$("[data-engine-refresh]")?.addEventListener("click",load);
document.addEventListener("funtastik:workspace-ready",load,{once:true});
if(root.dataset.restaurantId)setTimeout(load,0);
})();