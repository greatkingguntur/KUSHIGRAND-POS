(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
async function deleteDiningTable(restaurantId,table,refresh,say){
 if(table.merge_group_id){say("Split this merged table group before deleting the table.",true);return;}
 const active=await client.from("restaurant_orders").select("id",{count:"exact",head:true})
  .eq("restaurant_id",restaurantId).eq("table_id",table.id).not("status","in","(completed,cancelled,voided)");
 if(active.error){say(active.error.message,true);return;}
 if(active.count){say("This table has active orders. Complete or cancel them before deleting the table.",true);return;}
 const assignments=await client.from("dining_table_reservation_assignments").select("reservation_id")
  .eq("restaurant_id",restaurantId).eq("table_id",table.id);
 if(assignments.error){say(assignments.error.message,true);return;}
 const reservationIds=[...new Set((assignments.data||[]).map(x=>x.reservation_id).filter(Boolean))];
 if(reservationIds.length){
  const reservations=await client.from("dining_table_reservations").select("id,status")
   .eq("restaurant_id",restaurantId).in("id",reservationIds).in("status",["booked","seated"]);
  if(reservations.error){say(reservations.error.message,true);return;}
  if((reservations.data||[]).length){say("This table has active reservations. Complete or cancel them before deleting the table.",true);return;}
 }
 if(!window.confirm("Delete "+table.name+"? This cannot be undone."))return;
 const removed=await client.from("dining_tables").delete().eq("restaurant_id",restaurantId).eq("id",table.id);
 if(removed.error){say(removed.error.message,true);return;}
 say(table.name+" deleted.");await refresh();
}
function mount(){
 const restaurantId=root.dataset.restaurantId,grid=root.querySelector('[data-master-operations] .grid');
 if(!grid||grid.querySelector('[data-table-ops]'))return;
 const card=document.createElement("article");card.className="card";card.dataset.tableOps="";
 card.innerHTML='<h2>Floor layout, table operations & reservations</h2><p class="muted">Organise service areas, table shapes and positions, cleaning/block status, and guest reservations.</p><p data-tableops-message role="status" aria-live="polite"></p><form data-section-form><label>New section <input name="name" maxlength="60" required></label><button type="submit">Add section</button></form><form data-layout-form><label>Table <select name="table" data-layout-table required></select></label><label>Table name <input name="table_name" maxlength="40" required></label><label>Capacity <input name="capacity" type="number" min="1" max="50" value="2" required></label><label>Section <select name="section" data-layout-section></select></label><label>Shape <select name="shape"><option>rectangle</option><option>round</option><option>square</option></select></label><label>Position X <input name="x" type="number" step="0.1" value="0"></label><label>Position Y <input name="y" type="number" step="0.1" value="0"></label><label>Operational status <select name="operational"><option value="ready">Ready</option><option value="cleaning">Cleaning</option><option value="blocked">Blocked</option></select></label><button type="submit">Save table layout</button></form><form data-merge-form><h3>Merge tables</h3><label>Primary table <select name="primary" data-merge-primary required></select></label><label>Additional tables <select name="members" data-merge-members multiple size="4" required></select></label><button type="submit">Merge selected tables</button></form><form data-split-form><h3>Split merged table group</h3><label>Table <select name="table" data-split-table required></select></label><button type="submit">Split table group</button></form><form data-assign-form><h3>Assign waiter</h3><label>Table <select name="table" data-assign-table required></select></label><label>Waiter user ID <input name="server" placeholder="Staff user ID; blank to unassign"></label><button type="submit">Save waiter assignment</button></form><form data-reservation-form><h3>New reservation</h3><label>Guest name <input name="guest" maxlength="120" required></label><label>Phone <input name="phone" maxlength="40"></label><label>Party size <input name="party" type="number" min="1" max="50" value="2" required></label><label>Date and time <input name="when" type="datetime-local" required></label><label>Duration (minutes) <input name="duration" type="number" min="15" max="720" step="15" value="90"></label><label>Table <select name="table" data-reservation-table></select></label><label>Notes <textarea name="notes" maxlength="500"></textarea></label><button type="submit">Create reservation</button></form><section class="android-table-management" data-android-table-management>
 <div class="table-management-heading"><div><h2>Table management</h2><p class="muted">Live table status and service-area management</p></div><button type="button" data-table-refresh>Refresh</button></div>
 <div class="table-status-summary" data-table-status-summary></div>
 <label class="table-floor-filter">Floor / section <select data-table-floor-filter><option value="">All floors</option></select></label>
 <div class="table-management-tabs" role="tablist" aria-label="Table views"><button type="button" role="tab" aria-selected="true" data-table-view="grid">▦ Grid</button><button type="button" role="tab" aria-selected="false" data-table-view="floor">▱ Floor plan</button><button type="button" role="tab" aria-selected="false" data-table-view="reservations">▣ Reservations</button></div>
 <div data-table-grid-view><div class="android-table-grid" data-android-table-grid></div></div>
 <div data-table-floor-view hidden><div class="android-floor-plan" data-android-floor-plan></div></div>
 <div data-table-reservations-view hidden><div data-android-reservations></div></div>
 </section>
 <details class="table-admin-advanced"><summary>Advanced table administration</summary><h3>Tables</h3><div data-tableops-list></div><h3>Reservations</h3><div data-reservation-list></div></details>';
 grid.append(card);
  const style=document.createElement("style");style.textContent=".table-admin-advanced{margin-top:18px;padding:12px;border:1px solid var(--line);border-radius:12px}.table-admin-advanced>summary{cursor:pointer;font-weight:700}.android-table-management{margin:18px 0;padding:18px;border:1px solid var(--line);border-radius:16px;background:linear-gradient(145deg,var(--panel),#141f30)}.table-management-heading{display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap}.table-management-heading h2{margin:0}.table-management-heading p{margin:4px 0}.table-status-summary{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:10px;margin:16px 0}.table-status-pill{padding:12px;border:1px solid var(--line);border-radius:12px;background:#101827}.table-status-pill strong{display:block;font-size:1.4rem}.table-floor-filter{display:grid;gap:6px;max-width:420px;margin:12px 0}.table-floor-filter select{padding:12px;border:1px solid var(--line);border-radius:9px;background:#101827;color:var(--text)}.table-management-tabs{display:flex;gap:8px;border-bottom:1px solid var(--line);margin:16px 0}.table-management-tabs button{background:transparent;color:var(--muted);border:0;border-bottom:3px solid transparent;padding:12px;cursor:pointer}.table-management-tabs button[aria-selected=true]{color:var(--accent);border-bottom-color:var(--accent)}.android-table-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(190px,1fr));gap:12px}.android-table-card{position:relative;min-height:142px;padding:14px;border:1px solid var(--line);border-radius:14px;background:#101827;display:flex;flex-direction:column;gap:7px}.android-table-card header{padding:0;border:0;display:flex;justify-content:space-between;align-items:center}.android-table-card .table-name{font-size:1.12rem;font-weight:800}.android-table-card .table-state{font-weight:700}.table-state.available{color:#58b368}.table-state.occupied{color:#1fa7e8}.table-state.reserved{color:#3297ed}.table-state.cleaning,.table-state.blocked{color:#e7a33e}.table-card-actions{align-self:flex-end;background:transparent;color:var(--text);border:1px solid var(--line);border-radius:8px;padding:5px 9px}.android-floor-plan{position:relative;min-height:520px;overflow:auto;border:1px solid var(--line);border-radius:14px;background-image:linear-gradient(#ffffff0c 1px,transparent 1px),linear-gradient(90deg,#ffffff0c 1px,transparent 1px);background-size:32px 32px;background-color:#101827}.android-floor-table{position:absolute;width:132px;min-height:90px;padding:10px;border:1px solid var(--line);border-radius:12px;background:#1c2c42;color:var(--text);cursor:grab;touch-action:none}.android-floor-table:active{cursor:grabbing}.android-reservation-row{display:flex;justify-content:space-between;gap:12px;align-items:center;padding:12px;border-bottom:1px solid var(--line)}@media(max-width:650px){.table-status-summary{grid-template-columns:repeat(2,minmax(0,1fr))}.android-table-grid{grid-template-columns:repeat(2,minmax(0,1fr))}.android-table-card{min-height:130px}.android-floor-plan{min-height:440px}}"+".android-table-card{position:relative}.android-table-card .table-card-delete{width:auto;min-width:38px;min-height:38px;padding:6px 10px;background:#7f1d1d;color:#fff;border:1px solid #ef4444;border-radius:9px;font-size:1rem;line-height:1}.android-table-card .table-card-delete:hover,.android-table-card .table-card-delete:focus-visible{background:#991b1b;outline:2px solid #fecaca;outline-offset:2px}.android-table-card header{display:flex;align-items:center;justify-content:space-between;gap:8px}.tableops-row{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:12px;border:1px solid var(--line);border-radius:12px;margin:8px 0}.tableops-row small{display:block;color:var(--muted);margin-top:4px}.tableops-actions{position:relative;flex-shrink:0}.tableops-actions summary{cursor:pointer;list-style:none;font-size:1.5rem;padding:4px 12px}.tableops-actions summary::-webkit-details-marker{display:none}.tableops-menu{position:absolute;right:0;top:100%;z-index:8;min-width:220px;padding:8px;background:var(--panel,#182438);border:1px solid var(--line);border-radius:10px;box-shadow:0 8px 24px #0004}.tableops-menu button{display:block;width:100%;text-align:left;margin:2px 0;background:transparent;color:var(--text);border:0;padding:10px;border-radius:6px}.tableops-menu button:hover{background:var(--line)}";style.textContent+=".reservation-actions{display:flex;gap:6px;align-items:center;flex-wrap:wrap}.reservation-actions select,.reservation-actions button{padding:8px;border:1px solid var(--line);border-radius:8px;background:#101827;color:var(--text)}.reservation-actions button{background:var(--accent);color:#1b2431;font-weight:700}";card.append(style);
 const $=s=>card.querySelector(s),say=(s,bad=false)=>{const el=$("[data-tableops-message]");el.textContent=s;el.dataset.error=bad?"true":"false";};
 let activeTableView="grid",activeFloor="";
 function tableState(table){
  if(table.status==="occupied")return "Occupied";
  if(table.status==="reserved")return "Reserved";
  if(table.operational_status==="cleaning")return "Cleaning";
  if(table.operational_status==="blocked")return "Blocked";
  return "Available";
 }
 function renderAndroidTableViews(ts,ss,rs){
  const floors=[...new Set(ts.map(x=>x.section||"Main"))].sort((a,b)=>a.localeCompare(b));
  const floorSelect=$("[data-table-floor-filter]"),previous=floorSelect.value;
  floorSelect.innerHTML='<option value="">All floors</option>'+floors.map(x=>'<option value="'+esc(x)+'">'+esc(x)+'</option>').join("");
  floorSelect.value=floors.includes(activeFloor)?activeFloor:(floors.includes(previous)?previous:"");activeFloor=floorSelect.value;
  const filtered=ts.filter(x=>!activeFloor||(x.section||"Main")===activeFloor);
  const states=filtered.map(tableState);
  const counts=[["Available",states.filter(x=>x==="Available").length],["Occupied",states.filter(x=>x==="Occupied").length],["Reserved",states.filter(x=>x==="Reserved").length],["Total",filtered.length]];
  $("[data-table-status-summary]").innerHTML=counts.map(([label,count])=>'<div class="table-status-pill"><span>'+label+'</span><strong>'+count+'</strong></div>').join("");
  const cards=filtered.map(x=>{
   const state=tableState(x),stateClass=state.toLowerCase();
   return '<article class="android-table-card"><header><span aria-hidden="true">'+(x.shape==="round"?"◯":"▰")+'</span><span class="android-table-card-controls"><button type="button" class="table-card-delete" data-card-delete-table="'+x.id+'" aria-label="Delete '+esc(x.name)+'" title="Delete table">🗑</button><button type="button" class="table-card-actions" data-open-table-actions="'+x.id+'" aria-label="Table actions for '+esc(x.name)+'">⋮</button></span></header><strong class="table-name">'+esc(x.name)+'</strong><span>'+Number(x.capacity||0)+' seats · '+esc(x.section||"Main")+'</span><span class="table-state '+stateClass+'">'+state+'</span><small>'+((x.assigned_server_id)?"Server assigned":"No server assigned")+(x.merge_group_id?" · Merged":"")+'</small></article>';
  }).join("");
  $("[data-android-table-grid]").innerHTML=cards||'<p class="muted">No tables in this floor or section.</p>';
  const floor=$("[data-android-floor-plan]");
  floor.innerHTML=filtered.map((x,i)=>{
   const left=Math.max(1,Math.min(84,Number(x.position_x??((i%4)*.23+.04))*100)),top=Math.max(1,Math.min(80,Number(x.position_y??(Math.floor(i/4)*.18+.04))*100));
   return '<button type="button" class="android-floor-table" data-floor-table="'+x.id+'" style="left:'+left+'%;top:'+top+'%"><strong>'+esc(x.name)+'</strong><br><small>'+esc(tableState(x))+' · '+Number(x.capacity||0)+' seats</small></button>';
  }).join("")||'<p class="muted" style="padding:18px">Add tables to place them on the floor plan.</p>';
  $("[data-android-reservations]").innerHTML=(rs||[]).map(x=>'<div class="android-reservation-row"><span><strong>'+esc(x.guest_name)+'</strong><small>'+Number(x.party_size)+' guests · '+new Date(x.reservation_at).toLocaleString("en-IN")+' · '+esc(x.guest_phone||"No phone")+'</small></span><div class="reservation-actions"><select data-reservation-next="'+x.id+'" aria-label="Update reservation status"><option value="booked" '+(x.status==="booked"?"selected":"")+'>Booked</option><option value="seated" '+(x.status==="seated"?"selected":"")+'>Seated</option><option value="completed" '+(x.status==="completed"?"selected":"")+'>Completed</option><option value="cancelled" '+(x.status==="cancelled"?"selected":"")+'>Cancelled</option><option value="no_show" '+(x.status==="no_show"?"selected":"")+'>No show</option></select><button type="button" data-reservation-save="'+x.id+'">Save</button></div></div>').join("")||'<p class="muted">No upcoming reservations.</p>';
  $("[data-android-reservations]").querySelectorAll("[data-reservation-save]").forEach(button=>button.onclick=async()=>{
   const id=button.dataset.reservationSave,status=$("[data-reservation-next='"+id+"']").value;
   button.disabled=true;const {error}=await client.from("dining_table_reservations").update({status,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",id);
   button.disabled=false;if(error){say(error.message,true);return;}say("Reservation status updated to "+status+".");await load();
  });
  $("[data-android-table-grid]").querySelectorAll("[data-card-delete-table]").forEach(button=>button.onclick=async()=>{
   const table=ts.find(row=>row.id===button.dataset.cardDeleteTable);if(!table)return;
   await deleteDiningTable(restaurantId,table,load,say);
  });
  $("[data-android-table-grid]").querySelectorAll("[data-open-table-actions]").forEach(button=>button.onclick=()=>{
   const target=$("[data-tableops-list] [data-table-id='"+button.dataset.openTableActions+"'][data-table-action='edit']");
   if(target){const advanced=target.closest(".table-admin-advanced");if(advanced)advanced.open=true;target.closest("details")?.setAttribute("open","");target.scrollIntoView({behavior:"smooth",block:"center"});}
  });
  floor.querySelectorAll("[data-floor-table]").forEach(button=>{
   let startX=0,startY=0,dragging=false;
   button.onpointerdown=e=>{dragging=true;startX=e.clientX;startY=e.clientY;button.setPointerCapture(e.pointerId);};
   button.onpointerup=async e=>{
    if(!dragging)return;dragging=false;
    const dx=e.clientX-startX,dy=e.clientY-startY;if(Math.abs(dx)+Math.abs(dy)<8)return;
    const bounds=floor.getBoundingClientRect(),current=ts.find(x=>x.id===button.dataset.floorTable);if(!current)return;
    const x=Math.max(0,Math.min(1,(button.offsetLeft+dx)/Math.max(1,bounds.width-button.offsetWidth)));
    const y=Math.max(0,Math.min(1,(button.offsetTop+dy)/Math.max(1,bounds.height-button.offsetHeight)));
    const {error}=await client.from("dining_tables").update({position_x:x,position_y:y,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",current.id);
    if(error){say(error.message,true);return;}say(current.name+" position saved.");await load();
   };
  });
 }
 card.querySelectorAll("[data-table-view]").forEach(button=>button.addEventListener("click",()=>{
  activeTableView=button.dataset.tableView;
  card.querySelectorAll("[data-table-view]").forEach(x=>x.setAttribute("aria-selected",String(x===button)));
  $("[data-table-grid-view]").hidden=activeTableView!=="grid";
  $("[data-table-floor-view]").hidden=activeTableView!=="floor";
  $("[data-table-reservations-view]").hidden=activeTableView!=="reservations";
 }));
 $("[data-table-floor-filter]").addEventListener("change",e=>{activeFloor=e.target.value;load().catch(error=>say(error.message,true));});
 $("[data-table-refresh]").addEventListener("click",()=>load().catch(error=>say(error.message,true)));
 async function load(){
  const [tables,sections,reservations]=await Promise.all([
   client.from("dining_tables").select("id,name,section,capacity,status,shape,position_x,position_y,operational_status,assigned_server_id,merge_group_id").eq("restaurant_id",restaurantId).order("name"),
   client.from("dining_table_sections").select("id,name").eq("restaurant_id",restaurantId).eq("is_active",true).order("sort_order"),
   client.from("dining_table_reservations").select("id,guest_name,guest_phone,party_size,reservation_at,duration_minutes,status,notes").eq("restaurant_id",restaurantId).order("reservation_at",{ascending:true}).limit(50)
  ]);
  for(const r of [tables,sections,reservations])if(r.error)throw r.error;
  const ts=tables.data||[],ss=sections.data||[];
  renderAndroidTableViews(ts,ss,reservations.data||[]);
  const tableOpts=ts.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
  const mergeMembers=ts.filter(x=>!x.merge_group_id).map(x=>'<option value="'+x.id+'">'+esc(x.name)+' · '+esc(x.section||"Main")+'</option>').join("");
  $("[data-merge-members]").innerHTML=mergeMembers;
  $("[data-layout-table]").innerHTML=tableOpts;$("[data-reservation-table]").innerHTML='<option value="">Unassigned</option>'+tableOpts;$("[data-merge-primary]").innerHTML=tableOpts;$("[data-split-table]").innerHTML=ts.filter(x=>x.merge_group_id).map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");$("[data-assign-table]").innerHTML=tableOpts;
  $("[data-layout-section]").innerHTML='<option value="">Use table section text</option>'+ss.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
  $("[data-tableops-list]").innerHTML=ts.map(x=>'<article class="tableops-row"><div><strong>'+esc(x.name)+'</strong><small>'+esc(x.section)+' · '+x.capacity+' seats · '+esc(x.status)+' · '+esc(x.operational_status||"ready")+' · waiter: '+esc(x.assigned_server_id||"Unassigned")+' · '+(x.merge_group_id?"Merged":"Separate")+'</small></div><details class="tableops-actions"><summary aria-label="Table actions for '+esc(x.name)+'">⋮</summary><div class="tableops-menu"><button type="button" data-table-action="edit" data-table-id="'+x.id+'">Edit table / position</button><button type="button" data-table-action="delete" data-table-id="'+x.id+'">Delete table</button><button type="button" data-table-action="assign" data-table-id="'+x.id+'">Assign server</button><button type="button" data-table-action="merge" data-table-id="'+x.id+'">Merge with another table</button><button type="button" data-table-action="ready" data-table-id="'+x.id+'">Mark available / cleaned</button><button type="button" data-table-action="cleaning" data-table-id="'+x.id+'">Mark cleaning</button><button type="button" data-table-action="blocked" data-table-id="'+x.id+'">Block table</button></div></details></article>').join("")||'<p class="muted">No tables configured.</p>';
  $("[data-tableops-list]").querySelectorAll("[data-table-action]").forEach(button=>button.addEventListener("click",async()=>{
   const table=ts.find(row=>row.id===button.dataset.tableId);if(!table)return;
   const action=button.dataset.tableAction;button.closest("details")?.removeAttribute("open");
   if(action==="edit"){
    $("[data-layout-table]").value=table.id;$("[data-layout-section]").value="";$("[data-layout-form] [name=table_name]").value=table.name||"";$("[data-layout-form] [name=capacity]").value=table.capacity||2;
    $("[data-layout-form] [name=shape]").value=table.shape||"rectangle";
    $("[data-layout-form] [name=x]").value=table.position_x??0;$("[data-layout-form] [name=y]").value=table.position_y??0;$("[data-layout-form] [name=operational]").value=table.operational_status||"ready";
    $("[data-layout-form]").scrollIntoView({behavior:"smooth",block:"center"});say("Edit the selected table details and save.");
   }else if(action==="assign"){
    $("[data-assign-table]").value=table.id;$("[data-assign-form] [name=server]").value=table.assigned_server_id||"";$("[data-assign-form]").scrollIntoView({behavior:"smooth",block:"center"});say("Update the waiter assignment and save.");
   }else if(action==="merge"){
    $("[data-merge-primary]").value=table.id;$("[data-merge-form] [name=members]").focus();$("[data-merge-form]").scrollIntoView({behavior:"smooth",block:"center"});say("Enter the ID of the additional table to merge.");
   }else if(action==="delete"){
    await deleteDiningTable(restaurantId,table,load,say);
   }else{
    if(action==="ready"&&table.status==="occupied"){
     const active=await client.from("restaurant_orders").select("id",{count:"exact",head:true}).eq("restaurant_id",restaurantId).eq("table_id",table.id).not("status","in","(completed,cancelled,voided)");
     if(active.error){say(active.error.message,true);return;}if(active.count){say("This table still has active orders. Complete or cancel them before marking it available.",true);return;}
    }
    const patch=action==="ready"?{status:"available",operational_status:"ready"}:{operational_status:action};
    const updated=await client.from("dining_tables").update({...patch,updated_at:new Date().toISOString()}).eq("restaurant_id",restaurantId).eq("id",table.id);
    if(updated.error){say(updated.error.message,true);return;}say(action==="ready"?table.name+" marked available and cleaned.":table.name+" marked "+action+".");await load();
   }
  }));
  $("[data-reservation-list]").innerHTML=(reservations.data||[]).map(x=>'<p><strong>'+esc(x.guest_name)+'</strong> · '+x.party_size+' guests · '+new Date(x.reservation_at).toLocaleString('en-IN')+' · '+esc(x.status)+'</p>').join("")||'<p class="muted">No upcoming reservations.</p>';
 }
 card.querySelector("[data-section-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),name=String(fd.get("name")).trim();
  const {error}=await client.from("dining_table_sections").insert({restaurant_id:restaurantId,name});
  if(error){say(error.message,true);return;}say("Dining section created.");e.currentTarget.reset();await load();
 });
 card.querySelector("[data-layout-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),x=Number(fd.get("x")),y=Number(fd.get("y")),capacity=Number(fd.get("capacity")),tableName=String(fd.get("table_name")||"").trim();
  if(!tableName||!Number.isInteger(capacity)||capacity<1||capacity>50){say("Enter a table name and capacity between 1 and 50.",true);return;}
  if(!Number.isFinite(x)||!Number.isFinite(y)){say("Enter valid table coordinates.",true);return;}
  const patch={name:tableName,capacity,shape:fd.get("shape"),position_x:x,position_y:y,operational_status:fd.get("operational"),updated_at:new Date().toISOString()};
  if(fd.get("section")){const s=await client.from("dining_table_sections").select("name").eq("restaurant_id",restaurantId).eq("id",fd.get("section")).single();if(s.error){say(s.error.message,true);return;}patch.section=s.data.name;}
  const {error}=await client.from("dining_tables").update(patch).eq("restaurant_id",restaurantId).eq("id",fd.get("table"));
  if(error){say(error.message,true);return;}say("Table layout and operational status updated.");await load();
 });

 card.querySelector("[data-merge-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),primary=String(fd.get("primary")),members=[...e.currentTarget.elements.members.selectedOptions].map(x=>x.value);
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