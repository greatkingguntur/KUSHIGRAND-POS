(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
function mount(){
 const restaurantId=root.dataset.restaurantId;if(!restaurantId)return;
 const grid=root.querySelector('[data-master-operations] .grid');
 if(!grid||grid.querySelector('[data-kitchen-stations]'))return;
 const card=document.createElement("article");card.className="card";card.dataset.kitchenStations="";
 card.innerHTML='<h2>Kitchen stations & routing</h2><p class="muted">Create preparation stations and route each menu item to its responsible station.</p><p data-station-message role="status" aria-live="polite"></p><form data-station-form><label>Station name <input name="name" maxlength="80" required></label><label>Display order <input name="sort_order" type="number" min="0" step="1" value="0"></label><button type="submit">Add kitchen station</button></form><form data-route-form><label>Menu item <select name="item" required data-route-item></select></label><label>Kitchen station <select name="station" required data-route-station></select></label><button type="submit">Assign station</button></form><div data-station-list></div>';
 grid.append(card);
 const $=s=>card.querySelector(s),say=(s,bad=false)=>{const el=$("[data-station-message]");el.textContent=s;el.dataset.error=bad?"true":"false";};
 async function load(){
  const [stations,items,routes]=await Promise.all([
   client.from("kitchen_stations").select("id,name,is_active,sort_order").eq("restaurant_id",restaurantId).order("sort_order"),
   client.from("menu_items").select("id,name").eq("restaurant_id",restaurantId).order("name"),
   client.from("menu_item_kitchen_stations").select("menu_item_id,station_id,kitchen_stations(name)").eq("restaurant_id",restaurantId)
  ]);
  for(const r of [stations,items,routes])if(r.error)throw r.error;
  const st=stations.data||[],mi=items.data||[],rt=routes.data||[];
  $("[data-route-item]").innerHTML=mi.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
  $("[data-route-station]").innerHTML=st.filter(x=>x.is_active).map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
  $("[data-station-list]").innerHTML=st.map(x=>'<p><strong>'+esc(x.name)+'</strong> · '+(x.is_active?"Active":"Inactive")+' · '+rt.filter(r=>r.station_id===x.id).length+' routed items</p>').join("")||'<p class="muted">No kitchen stations configured.</p>';
 }
 card.querySelector("[data-station-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),name=String(fd.get("name")).trim(),sort=Number(fd.get("sort_order"));
  if(!Number.isInteger(sort)||sort<0){say("Display order must be a non-negative integer.",true);return;}
  const {error}=await client.from("kitchen_stations").insert({restaurant_id:restaurantId,name,sort_order:sort});
  if(error){say(error.message,true);return;}say("Kitchen station created.");e.currentTarget.reset();await load();
 });
 card.querySelector("[data-route-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget);
  const {error}=await client.from("menu_item_kitchen_stations").upsert({restaurant_id:restaurantId,menu_item_id:fd.get("item"),station_id:fd.get("station"),updated_at:new Date().toISOString()},{onConflict:"restaurant_id,menu_item_id"});
  if(error){say(error.message,true);return;}say("Menu item routed to the selected kitchen station.");await load();
 });
 load().catch(e=>say(e.message,true));
}
if(root.dataset.restaurantId)mount();
document.addEventListener("funtastik:workspace-ready",mount);
})();