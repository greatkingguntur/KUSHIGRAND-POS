(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
function mount(){
 const restaurantId=root.dataset.restaurantId;if(!restaurantId)return;
 const grid=root.querySelector('[data-master-operations] .grid');
 if(!grid||grid.querySelector('[data-table-ops]'))return;
 const card=document.createElement("article");card.className="card";card.dataset.tableOps="";
 card.innerHTML='<h2>Floor layout, table operations & reservations</h2><p class="muted">Organise service areas, table shapes and positions, cleaning/block status, and guest reservations.</p><p data-tableops-message role="status" aria-live="polite"></p><form data-section-form><label>New section <input name="name" maxlength="60" required></label><button type="submit">Add section</button></form><form data-layout-form><label>Table <select name="table" data-layout-table required></select></label><label>Section <select name="section" data-layout-section></select></label><label>Shape <select name="shape"><option>rectangle</option><option>round</option><option>square</option></select></label><label>Position X <input name="x" type="number" step="0.1" value="0"></label><label>Position Y <input name="y" type="number" step="0.1" value="0"></label><label>Operational status <select name="operational"><option value="ready">Ready</option><option value="cleaning">Cleaning</option><option value="blocked">Blocked</option></select></label><button type="submit">Save table layout</button></form><form data-merge-form><h3>Merge tables</h3><label>Primary table <select name="primary" data-merge-primary required></select></label><label>Additional table IDs (comma-separated) <input name="members" placeholder="Select table IDs below" required></label><button type="submit">Merge selected tables</button></form><form data-split-form><h3>Split merged table group</h3><label>Table <select name="table" data-split-table required></select></label><button type="submit">Split table group</button></form><form data-assign-form><h3>Assign waiter</h3><label>Table <select name="table" data-assign-table required></select></label><label>Waiter user ID <input name="server" placeholder="Staff user ID; blank to unassign"></label><button type="submit">Save waiter assignment</button></form><form data-reservation-form><h3>New reservation</h3><label>Guest name <input name="guest" maxlength="120" required></label><label>Phone <input name="phone" maxlength="40"></label><label>Party size <input name="party" type="number" min="1" max="50" value="2" required></label><label>Date and time <input name="when" type="datetime-local" required></label><label>Duration (minutes) <input name="duration" type="number" min="15" max="720" step="15" value="90"></label><label>Table <select name="table" data-reservation-table></select></label><label>Notes <textarea name="notes" maxlength="500"></textarea></label><button type="submit">Create reservation</button></form><h3>Tables</h3><div data-tableops-list></div><h3>Reservations</h3><div data-reservation-list></div>';
 grid.append(card);
 const $=s=>card.querySelector(s),say=(s,bad=false)=>{const el=$("[data-tableops-message]");el.textContent=s;el.dataset.error=bad?"true":"false";};
 async function load(){
  const [tables,sections,reservations]=await Promise.all([
   client.from("dining_tables").select("id,name,section,capacity,status,shape,position_x,position_y,operational_status,assigned_server_id,merge_group_id").eq("restaurant_id",restaurantId).order("name"),
   client.from("dining_table_sections").select("id,name").eq("restaurant_id",restaurantId).eq("is_active",true).order("sort_order"),
   client.from("dining_table_reservations").select("id,guest_name,guest_phone,party_size,reservation_at,duration_minutes,status,notes").eq("restaurant_id",restaurantId).order("reservation_at",{ascending:true}).limit(50)
  ]);
  for(const r of [tables,sections,reservations])if(r.error)throw r.error;
  const ts=tables.data||[],ss=sections.data||[];
  const tableOpts=ts.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
  $("[data-layout-table]").innerHTML=tableOpts;$("[data-reservation-table]").innerHTML='<option value="">Unassigned</option>'+tableOpts;$("[data-merge-primary]").innerHTML=tableOpts;$("[data-split-table]").innerHTML=ts.filter(x=>x.merge_group_id).map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");$("[data-assign-table]").innerHTML=tableOpts;
  $("[data-layout-section]").innerHTML='<option value="">Use table section text</option>'+ss.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
  $("[data-tableops-list]").innerHTML=ts.map(x=>'<p><strong>'+esc(x.name)+'</strong> · '+esc(x.shape)+' · ('+x.position_x+','+x.position_y+') · '+esc(x.operational_status)+' · waiter: '+esc(x.assigned_server_id||'Unassigned')+' · '+(x.merge_group_id?'Merged':'Separate')+'</p>').join("")||'<p class="muted">No tables configured.</p>';
  $("[data-reservation-list]").innerHTML=(reservations.data||[]).map(x=>'<p><strong>'+esc(x.guest_name)+'</strong> · '+x.party_size+' guests · '+new Date(x.reservation_at).toLocaleString('en-IN')+' · '+esc(x.status)+'</p>').join("")||'<p class="muted">No upcoming reservations.</p>';
 }
 card.querySelector("[data-section-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),name=String(fd.get("name")).trim();
  const {error}=await client.from("dining_table_sections").insert({restaurant_id:restaurantId,name});
  if(error){say(error.message,true);return;}say("Dining section created.");e.currentTarget.reset();await load();
 });
 card.querySelector("[data-layout-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),x=Number(fd.get("x")),y=Number(fd.get("y"));
  if(!Number.isFinite(x)||!Number.isFinite(y)){say("Enter valid table coordinates.",true);return;}
  const patch={shape:fd.get("shape"),position_x:x,position_y:y,operational_status:fd.get("operational"),updated_at:new Date().toISOString()};
  if(fd.get("section")){const s=await client.from("dining_table_sections").select("name").eq("restaurant_id",restaurantId).eq("id",fd.get("section")).single();if(s.error){say(s.error.message,true);return;}patch.section=s.data.name;}
  const {error}=await client.from("dining_tables").update(patch).eq("restaurant_id",restaurantId).eq("id",fd.get("table"));
  if(error){say(error.message,true);return;}say("Table layout and operational status updated.");await load();
 });

 card.querySelector("[data-merge-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),primary=String(fd.get("primary")),members=String(fd.get("members")).split(",").map(x=>x.trim()).filter(Boolean);
  const ids=[...new Set([primary,...members])];if(ids.length<2){say("Choose at least two distinct table IDs.",true);return;}
  const rows=await client.from("dining_tables").select("id,merge_group_id,operational_status").eq("restaurant_id",restaurantId).in("id",ids);
  if(rows.error){say(rows.error.message,true);return;}if((rows.data||[]).length!==ids.length){say("One or more tables do not belong to this restaurant.",true);return;}
  if(rows.data.some(x=>x.merge_group_id||x.operational_status!=="ready")){say("Only separate, ready tables can be merged.",true);return;}
  const group=await client.from("dining_table_groups").insert({restaurant_id:restaurantId,primary_table_id:primary}).select("id").single();
  if(group.error){say(group.error.message,true);return;}
  const updated=await client.from("dining_tables").update({merge_group_id:group.data.id,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).in("id",ids);
  if(updated.error){await client.from("dining_table_groups").delete().eq("restaurant_id",restaurantId).eq("id",group.data.id);say(updated.error.message,true);return;}
  say("Tables merged. Refreshing floor plan.");await load();
 });
 card.querySelector("[data-split-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),table=String(fd.get("table"));
  const selected=await client.from("dining_tables").select("merge_group_id").eq("restaurant_id",restaurantId).eq("id",table).single();
  if(selected.error||!selected.data?.merge_group_id){say(selected.error?.message||"This table is not part of a merged group.",true);return;}
  const groupId=selected.data.merge_group_id;
  const updated=await client.from("dining_tables").update({merge_group_id:null,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("merge_group_id",groupId);
  if(updated.error){say(updated.error.message,true);return;}
  const removed=await client.from("dining_table_groups").delete().eq("restaurant_id",restaurantId).eq("id",groupId);
  if(removed.error){say("Tables were separated, but group cleanup failed: "+removed.error.message,true);return;}
  say("Merged table group split.");await load();
 });
 card.querySelector("[data-assign-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),table=String(fd.get("table")),server=String(fd.get("server")||"").trim()||null;
  const {error}=await client.from("dining_tables").update({assigned_server_id:server,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",table);
  if(error){say(error.message,true);return;}say("Waiter assignment updated.");await load();
 });
 card.querySelector("[data-reservation-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),party=Number(fd.get("party")),duration=Number(fd.get("duration")),date=new Date(fd.get("when"));
  if(!Number.isInteger(party)||party<1||party>50||!Number.isInteger(duration)||duration<15||duration>720||Number.isNaN(date.getTime())){say("Check guest count, reservation date and duration.",true);return;}
  const {data,error}=await client.from("dining_table_reservations").insert({restaurant_id:restaurantId,guest_name:String(fd.get("guest")).trim(),guest_phone:String(fd.get("phone")||"").trim()||null,party_size:party,reservation_at:date.toISOString(),duration_minutes:duration,notes:String(fd.get("notes")||"").trim(),idempotency_key:crypto.randomUUID()}).select("id").single();
  if(error){say(error.message,true);return;}
  const table=fd.get("table");
  if(table){const assignment=await client.from("dining_table_reservation_assignments").insert({restaurant_id:restaurantId,reservation_id:data.id,table_id:table});if(assignment.error){say("Reservation saved, but table assignment failed: "+assignment.error.message,true);return;}}
  say("Reservation created.");e.currentTarget.reset();await load();
 });
 load().catch(e=>say(e.message,true));
}
if(root.dataset.restaurantId)mount();
document.addEventListener("funtastik:workspace-ready",mount);
})();