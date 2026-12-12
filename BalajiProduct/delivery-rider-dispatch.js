(()=>{"use strict";
const root=document.querySelector('[data-pos-workspace="delivery"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},db=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;
const $=s=>root.querySelector(s),esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const paise=v=>Math.round((Number(v)||0)*100),money=v=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format((Number(v)||0)/100);
let rid="",role="",riders=[],zones=[],assignments=[],orders=[],loading=false;
function msg(s,bad=false){const e=$("[data-delivery-message]");if(e){e.textContent=s;e.dataset.error=bad?"true":"false";}}
async function refresh(){
 if(!db||!root.dataset.restaurantId||loading)return;loading=true;rid=root.dataset.restaurantId;role=root.dataset.membershipRole||"";
 try{
  const [r,z,a,o]=await Promise.all([
   db.from("delivery_riders").select("*").eq("restaurant_id",rid).order("full_name"),
   db.from("delivery_zones").select("id,name").eq("restaurant_id",rid),
   db.from("delivery_rider_assignments").select("id,delivery_order_id,rider_id,status,distance_km,workload_at_assignment").eq("restaurant_id",rid).in("status",["assigned","picked_up"]),
   db.from("delivery_orders").select("id,status,priority,delivery_address").eq("restaurant_id",rid).in("status",["ready","assigned","picked_up","delivered"])
  ]);
  for(const x of [r,z,a,o])if(x.error)throw x.error;
  riders=r.data||[];zones=z.data||[];assignments=a.data||[];orders=o.data||[];
  renderRiders();renderDispatchControls();
 }catch(e){msg(e.message||"Rider dispatch could not load.",true);}finally{loading=false;}
}
function renderRiders(){
 const body=$("[data-rider-list]");if(!body)return;
 body.innerHTML=riders.map(r=>{const n=assignments.filter(a=>a.rider_id===r.id).length;const zn=zones.filter(z=>(r.service_zone_ids||[]).includes(z.id)).map(z=>z.name);
 return '<tr><td>'+esc(r.full_name)+'<br><small>'+esc(r.phone)+'</small></td><td>'+esc((r.vehicle_type||"").replaceAll("_"," "))+' '+esc(r.vehicle_registration)+'</td><td>'+esc(zn.join(", ")||"All zones")+'</td><td>'+n+' / '+r.max_active_deliveries+'</td><td>'+money(r.incentive_per_delivery_paise)+'</td><td>'+(!r.is_active?"Inactive":r.is_available?"Available":"Unavailable")+'</td><td><button class="secondary" type="button" data-rider-availability="'+r.id+'" data-value="'+(!r.is_available)+'">'+(r.is_available?"Set unavailable":"Set available")+'</button><button class="secondary" type="button" data-rider-active="'+r.id+'" data-value="'+(!r.is_active)+'">'+(r.is_active?"Deactivate":"Activate")+'</button></td></tr>';
 }).join("")||'<tr><td colspan="7">No riders registered.</td></tr>';
 const select=$("[data-rider-zones]");if(select){const selected=[...select.selectedOptions].map(x=>x.value);select.innerHTML=zones.map(z=>'<option value="'+esc(z.id)+'">'+esc(z.name)+'</option>').join("");[...select.options].forEach(x=>x.selected=selected.includes(x.value));}
}
function renderDispatchControls(){
 root.querySelectorAll(".order").forEach(card=>{
  const heading=card.querySelector("h3"),match=heading?.textContent.match(/Delivery #([^\s]+)/);if(!match)return;
  const order=orders.find(o=>String(o.id)===card.dataset.deliveryId)||null;
  // The order ID is sourced from the existing action controls, not displayed order number.
  const action=card.querySelector("[data-transition],[data-accept],[data-history]");const id=action?.dataset.transition||action?.dataset.accept||action?.dataset.history;if(!id)return;
  const data=orders.find(o=>o.id===id);if(!data||!["ready","assigned","picked_up","delivered"].includes(data.status))return;
  let panel=card.querySelector("[data-dispatch-panel]");if(!panel){panel=document.createElement("div");panel.dataset.dispatchPanel="";panel.className="row";card.querySelector("div")?.append(panel);}
  const assignment=assignments.find(a=>a.delivery_order_id===id),rider=assignment&&riders.find(r=>r.id===assignment.rider_id);
  panel.innerHTML=(rider?'<span class="pill">Rider: '+esc(rider.full_name)+'</span>':'')+
   (["ready","assigned"].includes(data.status)?'<select aria-label="Choose rider" data-choice="'+id+'"><option value="">Choose rider</option>'+riders.filter(r=>r.is_active).map(r=>'<option value="'+r.id+'">'+esc(r.full_name)+(r.is_available?"":" (unavailable)")+'</option>').join("")+'</select><label><input type="checkbox" data-override="'+id+'"> Manager override</label><button type="button" data-assign="'+id+'">Assign / reassign</button><button type="button" class="secondary" data-auto="'+id+'">Auto assign</button>':'')+
   (["picked_up","delivered"].includes(data.status)?'<button type="button" class="secondary" data-proof="'+id+'">Proof of delivery</button>':'')+
   (["ready","assigned","picked_up"].includes(data.status)?'<button type="button" class="secondary" data-failed="'+id+'">Failed / return</button>':'');
 });
}
const observer=new MutationObserver(()=>renderDispatchControls());const list=$("[data-order-list]");if(list)observer.observe(list,{childList:true,subtree:true});
$("[data-rider-form]")?.addEventListener("submit",async e=>{
 e.preventDefault();if(!["owner","manager"].includes(role)){msg("Only owners and managers can register riders.",true);return;}
 const f=e.currentTarget,v=Object.fromEntries(new FormData(f)),zonesSelected=[...f.querySelector('[name="service_zone_ids"]').selectedOptions].map(x=>x.value);
 const payload={restaurant_id:rid,full_name:v.full_name.trim(),phone:v.phone.trim(),email:v.email||null,vehicle_type:v.vehicle_type,vehicle_registration:v.vehicle_registration||"",max_active_deliveries:Number(v.max_active_deliveries),incentive_per_delivery_paise:paise(v.incentive),service_zone_ids:zonesSelected,current_latitude:v.current_latitude?Number(v.current_latitude):null,current_longitude:v.current_longitude?Number(v.current_longitude):null};
 const b=f.querySelector('[type="submit"]');b.disabled=true;try{const {error}=await db.from("delivery_riders").insert(payload);if(error)throw error;f.reset();await refresh();msg("Rider registered successfully.");}catch(x){msg(x.message||"Rider registration failed.",true);}finally{b.disabled=false;}
});
root.addEventListener("click",async e=>{
 const av=e.target.closest("[data-rider-availability]");if(av){try{const {error}=await db.from("delivery_riders").update({is_available:av.dataset.value==="true",updated_at:new Date().toISOString()}).eq("restaurant_id",rid).eq("id",av.dataset.riderAvailability);if(error)throw error;await refresh();}catch(x){msg(x.message,true);}return;}
 const ac=e.target.closest("[data-rider-active]");if(ac){try{const {error}=await db.from("delivery_riders").update({is_active:ac.dataset.value==="true",is_available:ac.dataset.value==="true",updated_at:new Date().toISOString()}).eq("restaurant_id",rid).eq("id",ac.dataset.riderActive);if(error)throw error;await refresh();}catch(x){msg(x.message,true);}return;}
 const manual=e.target.closest("[data-assign]");if(manual){const id=manual.dataset.assign,rider=$('[data-choice="'+id+'"]').value;if(!rider){msg("Choose a rider first.",true);return;}manual.disabled=true;try{const {error}=await db.rpc("assign_delivery_rider",{p_restaurant_id:rid,p_delivery_order_id:id,p_rider_id:rider,p_override_unavailable:$('[data-override="'+id+'"]').checked,p_reason:"Manual dispatch"});if(error)throw error;await refresh();msg("Rider assigned.");}catch(x){msg(x.message||"Assignment failed.",true);manual.disabled=false;}return;}
 const auto=e.target.closest("[data-auto]");if(auto){auto.disabled=true;try{const {error}=await db.rpc("auto_assign_delivery_rider",{p_restaurant_id:rid,p_delivery_order_id:auto.dataset.auto});if(error)throw error;await refresh();msg("Rider automatically assigned using priority, zone, distance and workload.");}catch(x){msg(x.message||"No eligible rider found.",true);auto.disabled=false;}return;}
 const proof=e.target.closest("[data-proof]");if(proof){const recipient=prompt("Recipient name:"),reference=prompt("Proof reference (photo URL, signature or OTP reference):");if(!recipient?.trim()||!reference?.trim())return;try{const {error}=await db.rpc("record_delivery_proof",{p_restaurant_id:rid,p_delivery_order_id:proof.dataset.proof,p_proof:{recipient_name:recipient.trim(),proof_reference:reference.trim(),recorded_at:new Date().toISOString()}});if(error)throw error;msg("Proof of delivery recorded.");}catch(x){msg(x.message||"Could not record proof.",true);}return;}
 const failed=e.target.closest("[data-failed]");if(failed){const reason=prompt("Failed delivery / return reason:");if(!reason?.trim())return;const returned=confirm("Was the order returned to the restaurant?");try{const {error}=await db.rpc("record_delivery_failure",{p_restaurant_id:rid,p_delivery_order_id:failed.dataset.failed,p_reason:reason.trim(),p_returned:returned});if(error)throw error;await refresh();msg("Failure reason and return status recorded.");}catch(x){msg(x.message||"Could not record delivery failure.",true);}return;}
});
document.addEventListener("funtastik:workspace-ready",refresh,{once:true});if(root.dataset.restaurantId)refresh();setInterval(()=>{if(document.visibilityState==="visible")refresh();},15000);
})();