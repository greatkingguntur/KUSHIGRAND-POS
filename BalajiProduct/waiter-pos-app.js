(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="waiter"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format(n/100);
let rid="",tables=[],menu=[],options=[],groups=[],cartsByTable=new Map(),selectedMenuId="",orderTab="active",tableView="grid",selectedTableIds=new Set();
function msg(s,bad=false){const el=$("[data-waiter-message]");el.textContent=s;el.dataset.error=bad?"true":"false";el.hidden=!s;}
function esc(s){return String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));}
function selectedTable(){return $("[data-table-select]").value||"";}
function cartStorageKey(id){return "funtastik:waiter-cart:"+rid+":"+id;}
function persistCart(id){if(!id)return;try{localStorage.setItem(cartStorageKey(id),JSON.stringify(cartsByTable.get(id)||[]));}catch(error){console.warn("Waiter cart could not be persisted",error);}}
function currentCart(){const id=selectedTable();if(!id)return [];if(!cartsByTable.has(id)){let saved=[];try{const raw=localStorage.getItem(cartStorageKey(id));const parsed=raw?JSON.parse(raw):[];if(Array.isArray(parsed))saved=parsed.filter(x=>x&&typeof x.id==="string"&&Number.isInteger(x.quantity)&&x.quantity>0);}catch(error){console.warn("Saved waiter cart could not be restored",error);}cartsByTable.set(id,saved);}return cartsByTable.get(id);}
function positionTableMenu(details){const summary=details.querySelector("summary"),menu=details.querySelector(".waiter-table-menu");if(!summary||!menu)return;menu.style.position="fixed";menu.style.visibility="hidden";menu.style.display="grid";menu.style.width=Math.min(260,window.innerWidth-24)+"px";menu.style.maxHeight=Math.max(140,window.innerHeight-32)+"px";menu.style.overflowY="auto";const r=summary.getBoundingClientRect(),w=menu.getBoundingClientRect().width,h=menu.getBoundingClientRect().height;const left=Math.max(12,Math.min(window.innerWidth-w-12,r.right-w));const below=window.innerHeight-r.bottom;const top=below>=Math.min(h,260)?r.bottom+6:Math.max(12,r.top-Math.min(h,window.innerHeight-24)-6);menu.style.left=left+"px";menu.style.top=top+"px";menu.style.right="auto";menu.style.visibility="visible";}
function naturalTableSort(a,b){const ma=String(a.name||"").match(/^Table\s+(\d+)$/i),mb=String(b.name||"").match(/^Table\s+(\d+)$/i);if(ma&&mb)return Number(ma[1])-Number(mb[1]);if(ma)return -1;if(mb)return 1;return String(a.name||"").localeCompare(String(b.name||""),undefined,{numeric:true,sensitivity:"base"});}
function canManageTables(){const role=String($("[data-workspace-role]")?.textContent||"").trim().toLowerCase();return /(^|\\b)(owner|manager)(\\b|$)/.test(role);}
async function deleteWaiterTable(table){return deleteWaiterTables([table]);}
async function deleteWaiterTables(selected){
 if(!canManageTables()){msg("Only restaurant owners and managers can delete tables.",true);return;}
 const targets=[...new Map(selected.filter(Boolean).map(t=>[t.id,t])).values()];
 if(!targets.length){msg("Select at least one table to delete.",true);return;}
 const terminal=new Set(["served","completed","cancelled","voided"]),checks=[];
 msg("Checking selected tables before deletion…");
 for(const table of targets){
  if(table.merge_group_id){msg(table.name+" belongs to a merged table group. Split it before deleting selected tables.",true);return;}
  const orders=await client.from("restaurant_orders").select("id,status").eq("restaurant_id",rid).eq("table_id",table.id);
  if(orders.error){msg("Could not check "+table.name+": "+orders.error.message,true);return;}
  const active=(orders.data||[]).filter(order=>!terminal.has(String(order.status||"").toLowerCase()));
  if(active.length){msg("Cannot delete selected tables. "+table.name+" has "+active.length+" active order(s). Complete, serve or cancel them first.",true);return;}
  const assignments=await client.from("dining_table_reservation_assignments").select("reservation_id").eq("restaurant_id",rid).eq("table_id",table.id);
  if(assignments.error){msg("Could not check reservations for "+table.name+": "+assignments.error.message,true);return;}
  const ids=[...new Set((assignments.data||[]).map(x=>x.reservation_id).filter(Boolean))];
  if(ids.length){
   const reservations=await client.from("dining_table_reservations").select("id,status").eq("restaurant_id",rid).in("id",ids).in("status",["booked","seated"]);
   if(reservations.error){msg("Could not check reservations for "+table.name+": "+reservations.error.message,true);return;}
   if((reservations.data||[]).length){msg("Cannot delete selected tables. "+table.name+" has active reservations. Complete or cancel them first.",true);return;}
  }
  checks.push({table,orders:orders.data||[]});
 }
 const names=targets.map(t=>t.name);
 const prompt=targets.length===1?"Permanently delete "+names[0]+"?":"Permanently delete these "+targets.length+" tables?\n\n"+names.join(", ");
 if(!window.confirm(prompt+"\n\nCompleted order history will be kept, but detached from these tables."))return;
 msg("Deleting "+targets.length+" selected table"+(targets.length===1?"":"s")+"…");
 for(const {table,orders} of checks){
  if(orders.length){
   const detached=await client.from("restaurant_orders").update({table_id:null,updated_at:new Date().toISOString()}).eq("restaurant_id",rid).eq("table_id",table.id);
   if(detached.error){msg("Could not preserve order history for "+table.name+": "+detached.error.message,true);return;}
  }
  const unassigned=await client.from("dining_table_reservation_assignments").delete().eq("restaurant_id",rid).eq("table_id",table.id);
  if(unassigned.error){msg("Could not remove reservation links for "+table.name+": "+unassigned.error.message,true);return;}
 }
 const {data:removed,error}=await client.from("dining_tables").delete().eq("restaurant_id",rid).in("id",targets.map(t=>t.id)).select("id");
 if(error){msg("Selected tables were not deleted: "+error.message,true);return;}
 const removedIds=new Set((removed||[]).map(x=>x.id));
 if(removedIds.size!==targets.length){msg("Only "+removedIds.size+" of "+targets.length+" tables were deleted. Check owner/manager permissions and table-delete policies.",true);await refresh();return;}
 selectedTableIds.clear();
 msg(targets.length+" table"+(targets.length===1?"":"s")+" permanently deleted. Completed order history was retained.");
 await refresh();
}
function normalizeTableShape(value){
 const shape=String(value||"").trim().toLowerCase();
 if(["round","circle","circular"].includes(shape))return "round";
 if(["square"].includes(shape))return "square";
 return "rectangle";
}
function canvasSelectedTableId(){
 return root.dataset.selectedFloorTableId||$("[data-waiter-floor-canvas] [data-floor-table].selected")?.dataset.floorTable||"";
}
function renderWaiterFloorPlan(){
 const canvas=$("[data-waiter-floor-canvas]");if(!canvas)return;
 const floor=$("[data-waiter-floor]").value;
 const rows=tables.filter(t=>!floor||(t.section||"Main")===floor).slice().sort(naturalTableSort);
 const canvasWidth=canvas.clientWidth||800;
 const allUnplaced=rows.length>0&&rows.every(t=>Number(t.position_x||0)===0&&Number(t.position_y||0)===0);
 const shapes={round:{w:104,h:104},square:{w:108,h:108},rectangle:{w:180,h:84}};
 const positions=rows.map((t,i)=>{
  // Keep the normalized shape name separate from its dimensions.
  const shape=normalizeTableShape(t.shape);
  const dimensions=shapes[shape];
  const storedX=Number(t.position_x),storedY=Number(t.position_y);
  // Legacy values between 0 and 1 were normalized fractions; convert once to pixel coordinates.
  const legacy=!allUnplaced&&storedX>=0&&storedX<=1&&storedY>=0&&storedY<=1&&(storedX!==0||storedY!==0);
  const left=allUnplaced?(24+(i%4)*174):legacy?Math.round(storedX*Math.max(1,canvasWidth-dimensions.w)):Number.isFinite(storedX)&&storedX>=0?storedX:(24+(i%4)*174);
  const top=allUnplaced?(24+Math.floor(i/4)*132):legacy?Math.round(storedY*Math.max(1,canvas.clientHeight-dimensions.h)):Number.isFinite(storedY)&&storedY>=0?storedY:(24+Math.floor(i/4)*132);
  return {t,shape,dimensions,left,top};
 });
 canvas.innerHTML=positions.map(({t,shape,dimensions,left,top})=>{
  const radius=shape==="round"?"50%":"10px";
  return '<button type="button" class="waiter-floor-table '+shape+'" data-floor-table="'+t.id+'" style="left:'+left+'px;top:'+top+'px;width:'+dimensions.w+'px;min-width:'+dimensions.w+'px;max-width:'+dimensions.w+'px;height:'+dimensions.h+'px;min-height:'+dimensions.h+'px;max-height:'+dimensions.h+'px;box-sizing:border-box;flex:none;border-radius:'+radius+'"><strong>'+esc(t.name)+'</strong><small>'+Number(t.capacity||0)+' seats</small><span>'+esc(t.status||"available")+'</span></button>';
 }).join("")||'<p class="muted" style="padding:18px">No tables configured for this floor.</p>';
 canvas.querySelectorAll("[data-floor-table]").forEach(button=>{
  let drag=null,wasDragged=false;
  button.onclick=()=>{
   if(wasDragged){wasDragged=false;return;}
   if(!canManageTables()){msg("Floor plan editing is available to restaurant owners and managers.",true);return;}
   canvas.querySelectorAll("[data-floor-table]").forEach(x=>x.classList.remove("selected"));
   button.classList.add("selected");
   const id=button.dataset.floorTable,table=tables.find(x=>x.id===id);
   root.dataset.selectedFloorTableId=id;
   $("[data-floor-selected]").value=table?.name||id;
   $("[data-floor-shape]").value=normalizeTableShape(table?.shape);
   const form=$("[data-floor-shape-form]");if(form)form.hidden=false;
  };
  button.onpointerdown=e=>{
   if(!canManageTables()){msg("Floor plan editing is available to restaurant owners and managers.",true);return;}
   if(e.button!==undefined&&e.button!==0)return;
   const canvasRect=canvas.getBoundingClientRect(),tableRect=button.getBoundingClientRect();
   drag={pointerId:e.pointerId,grabX:e.clientX-tableRect.left,grabY:e.clientY-tableRect.top,startX:e.clientX,startY:e.clientY,canvasRect};
   wasDragged=false;
   // Do not cancel pointerdown: doing so can suppress the subsequent click on some browsers.
   // Capture only after the pointer actually starts moving.
  };
  button.onpointermove=e=>{
   if(!drag||e.pointerId!==drag.pointerId)return;
   if(Math.abs(e.clientX-drag.startX)+Math.abs(e.clientY-drag.startY)>2)wasDragged=true;
   if(!wasDragged)return;
   if(!button.hasPointerCapture(e.pointerId))button.setPointerCapture(e.pointerId);
   const rect=canvas.getBoundingClientRect();
   const left=Math.max(0,Math.min(canvas.clientWidth-button.offsetWidth,e.clientX-rect.left-drag.grabX));
   const top=Math.max(0,Math.min(canvas.clientHeight-button.offsetHeight,e.clientY-rect.top-drag.grabY));
   button.style.left=left+"px";button.style.top=top+"px";
  };
  const finishDrag=async e=>{
   if(!drag||e.pointerId!==drag.pointerId)return;
   const moved=wasDragged;drag=null;
   if(!moved)return;
   const left=Math.max(0,Math.min(canvas.clientWidth-button.offsetWidth,parseFloat(button.style.left)||0));
   const top=Math.max(0,Math.min(canvas.clientHeight-button.offsetHeight,parseFloat(button.style.top)||0));
   const {data:saved,error}=await client.from("dining_tables").update({position_x:left,position_y:top,updated_at:new Date().toISOString()}).eq("restaurant_id",rid).eq("id",button.dataset.floorTable).select("id,position_x,position_y").maybeSingle();
   if(error){msg(error.message||"Could not save table position.",true);await refresh();return;}
   // Supabase UPDATE can return no error but affect zero rows when RLS filters the row.
   // Never report success or keep the optimistic position unless the database confirms the update.
   if(!saved){msg("Table position was not saved. Check your owner/manager access and dining-table update permission.",true);await refresh();return;}
   const table=tables.find(x=>x.id===button.dataset.floorTable);
   if(table){table.position_x=saved.position_x;table.position_y=saved.position_y;}
   msg((table?.name||"Table")+" position saved.");
  };
  button.onpointerup=finishDrag;
  button.onpointercancel=()=>{drag=null;};
 });
 root.dispatchEvent(new CustomEvent("funtastik:floor-rendered",{detail:{restaurantId:rid,section:floor}}));
}
function renderTablePicker(){
 const counts=["available","occupied","reserved","cleaning","blocked"];
 const status=t=>t.status==="occupied"?"occupied":t.status==="reserved"?"reserved":(t.operational_status||"ready")==="cleaning"?"cleaning":(t.operational_status||"ready")==="blocked"?"blocked":"available";
 const floorSelect=$("[data-waiter-floor]"),floors=[...new Set(tables.map(t=>t.section||"Main"))].sort((a,b)=>a.localeCompare(b,undefined,{numeric:true,sensitivity:"base"}));
 const previous=floorSelect.value;floorSelect.innerHTML='<option value="">All floors</option>'+floors.map(x=>'<option value="'+esc(x)+'">'+esc(x)+'</option>').join("");floorSelect.value=floors.includes(previous)?previous:"";
 const filtered=tables.filter(t=>!floorSelect.value||(t.section||"Main")===floorSelect.value).slice().sort(naturalTableSort);
 $("[data-waiter-table-counts]").innerHTML=[["Available","available"],["Occupied","occupied"],["Reserved","reserved"],["Total","total"]].map(([label,key])=>'<span>'+label+'<strong>'+ (key==="total"?tables.length:tables.filter(t=>status(t)===key).length)+'</strong></span>').join("");
 const selected=selectedTable();
 $("[data-waiter-table-grid]").innerHTML='<div class="waiter-bulk-tools"><label><input type="checkbox" data-select-visible-tables> Select all shown</label><span data-selected-table-count>'+selectedTableIds.size+' selected</span><button type="button" class="btn secondary" data-delete-selected-tables '+(selectedTableIds.size?'':'disabled')+'>Delete selected</button></div>'+filtered.map(t=>{const s=status(t),disabled=!["available","occupied"].includes(s);const tableShape=normalizeTableShape(t.shape);return '<article class="waiter-table-card-wrap shape-'+tableShape+'"><label class="waiter-table-multi-select"><input type="checkbox" data-select-table="'+t.id+'" '+(selectedTableIds.has(t.id)?'checked':'')+'> Select</label><button type="button" class="waiter-table-card shape-'+tableShape+'" data-table-shape="'+tableShape+'" data-pick-table="'+t.id+'" aria-pressed="'+(selected===t.id)+'" '+(disabled?'disabled':'')+'><strong>'+esc(t.name)+'</strong><small>'+esc(t.section||"Main")+' · '+Number(t.capacity||0)+' seats</small><b class="'+s+'">'+s.charAt(0).toUpperCase()+s.slice(1)+'</b></button><details class="waiter-table-actions"><summary aria-label="Table actions for '+esc(t.name)+'" title="Table actions">⋮</summary><div class="waiter-table-menu"><strong>'+esc(t.name)+'</strong>'+(s==="occupied"?'<button type="button" data-table-release="'+t.id+'">Release table</button>':'<button type="button" data-table-status="ready" data-table-id="'+t.id+'">Mark available / cleaned</button>')+'<button type="button" data-table-status="cleaning" data-table-id="'+t.id+'">Mark cleaning</button><button type="button" data-table-status="blocked" data-table-id="'+t.id+'">Block table</button><button type="button" data-table-delete="'+t.id+'">Delete table</button><a href="master-pos.html#table-management">Edit, assign, merge / split or transfer order</a></div></details></article>';}).join("")||'<p class="muted">No tables configured for this floor.</p>';
 $("[data-waiter-table-grid]").querySelectorAll("[data-select-table]").forEach(input=>input.onchange=()=>{if(input.checked)selectedTableIds.add(input.dataset.selectTable);else selectedTableIds.delete(input.dataset.selectTable);const count=$("[data-selected-table-count]");if(count)count.textContent=selectedTableIds.size+" selected";const del=$("[data-delete-selected-tables]");if(del)del.disabled=!selectedTableIds.size;});
 const selectVisible=$("[data-select-visible-tables]");if(selectVisible){selectVisible.checked=filtered.length>0&&filtered.every(t=>selectedTableIds.has(t.id));selectVisible.indeterminate=filtered.some(t=>selectedTableIds.has(t.id))&&!selectVisible.checked;selectVisible.onchange=()=>{filtered.forEach(t=>selectVisible.checked?selectedTableIds.add(t.id):selectedTableIds.delete(t.id));renderTablePicker();};}
 const deleteSelected=$("[data-delete-selected-tables]");if(deleteSelected)deleteSelected.onclick=()=>deleteWaiterTables(tables.filter(t=>selectedTableIds.has(t.id)));
 $("[data-waiter-table-grid]").querySelectorAll("[data-pick-table]").forEach(button=>button.onclick=()=>{const select=$("[data-table-select]");select.value=button.dataset.pickTable;select.dispatchEvent(new Event("change",{bubbles:true}));renderTablePicker();});
 $("[data-waiter-table-grid]").querySelectorAll(".waiter-table-actions").forEach(details=>details.addEventListener("toggle",()=>{if(!details.open)return;$("[data-waiter-table-grid]").querySelectorAll(".waiter-table-actions[open]").forEach(other=>{if(other!==details)other.open=false;});positionTableMenu(details);}));
 $("[data-waiter-table-grid]").querySelectorAll("[data-table-release]").forEach(button=>button.onclick=async()=>{button.disabled=true;const tableId=button.dataset.tableRelease;try{const {data:orders,error}=await client.from("restaurant_orders").select("id,status").eq("restaurant_id",rid).eq("table_id",tableId);if(error)throw error;const terminal=new Set(["served","completed","cancelled","voided"]);const pending=(orders||[]).filter(order=>!terminal.has(String(order.status||"").toLowerCase()));if(pending.length){const stages=[...new Set(pending.map(order=>String(order.status||"unknown").replaceAll("_"," ").toUpperCase()))];msg("Cannot release this table yet. It has "+pending.length+" order(s) not yet served ("+stages.join(", ")+"). Complete and serve every order from Kitchen / Active Orders first.",true);button.disabled=false;return;}const result=await client.from("dining_tables").update({status:"available",operational_status:"ready",updated_at:new Date().toISOString()}).eq("restaurant_id",rid).eq("id",tableId).eq("status","occupied");if(result.error)throw result.error;msg("Table released and marked available.");await refresh();}catch(error){msg(error.message||"Could not release table.",true);button.disabled=false;}});
 $("[data-waiter-table-grid]").querySelectorAll("[data-table-delete]").forEach(button=>button.onclick=async()=>{const table=tables.find(t=>t.id===button.dataset.tableDelete);if(table)await deleteWaiterTable(table);});
 if(!root.dataset.tableMenuDismissBound){root.dataset.tableMenuDismissBound="true";document.addEventListener("click",event=>{if(!event.target.closest(".waiter-table-actions"))root.querySelectorAll(".waiter-table-actions[open]").forEach(details=>details.open=false);});window.addEventListener("resize",()=>root.querySelectorAll(".waiter-table-actions[open]").forEach(positionTableMenu));window.addEventListener("scroll",()=>root.querySelectorAll(".waiter-table-actions[open]").forEach(positionTableMenu),true);}
 $("[data-waiter-table-grid]").querySelectorAll("[data-table-status]").forEach(button=>button.onclick=async()=>{button.disabled=true;const {error}=await client.from("dining_tables").update({operational_status:button.dataset.tableStatus,updated_at:new Date().toISOString()}).eq("restaurant_id",rid).eq("id",button.dataset.tableId);if(error){msg(error.message||"Could not update table status.",true);button.disabled=false;return;}msg("Table status updated.");await refresh();});
}
function foodBadge(item){const n=String(item.name||"").toLowerCase();if(item.is_vegetarian!==false)return '<span class="food-mark veg" title="Vegetarian" aria-label="Vegetarian">🌿</span>';if(/prawn|shrimp/.test(n))return '<span class="food-mark nonveg" title="Prawns" aria-label="Prawns">🦐</span>';if(/fish|fillet|surmai|rohu|pomfret|tilapia|salmon|tuna/.test(n))return '<span class="food-mark nonveg" title="Fish" aria-label="Fish">🐟</span>';if(/chicken/.test(n))return '<span class="food-mark nonveg" title="Chicken" aria-label="Chicken">🍗</span>';return '<span class="food-mark nonveg" title="Non-vegetarian" aria-label="Non-vegetarian">🍖</span>';}
function renderMenu(){
 const q=$("[data-menu-search]").value.trim().toLocaleLowerCase();
 const filtered=menu.filter(x=>!q||x.name.toLocaleLowerCase().includes(q));
 $("[data-menu-results]").innerHTML=filtered.map(x=>'<button type="button" class="menu-result" data-menu-add="'+x.id+'"><span>'+foodBadge(x)+' <strong>'+esc(x.name)+'</strong><small>'+money(x.price_paise)+'</small></span><b aria-hidden="true">＋</b></button>').join("")||'<p class="muted">No menu items match your search.</p>';
 $("[data-menu-results]").querySelectorAll("[data-menu-add]").forEach(b=>b.onclick=()=>addMenuItem(b.dataset.menuAdd));
}
function renderOptionChoices(){const id=selectedMenuId,list=options.filter(x=>x.menu_item_id===id);$("[data-option-select]").innerHTML=groups.filter(g=>g.menu_item_id===id).map(g=>{const children=list.filter(o=>o.option_group_id===g.id);return children.length?'<optgroup label="'+esc(g.name)+(g.is_required?' · required':'')+'">'+children.map(x=>'<option value="'+x.id+'">'+esc(x.name)+' ('+(x.price_delta_paise>=0?'+':'')+money(x.price_delta_paise)+')</option>').join("")+'</optgroup>':'';}).join("");}
function addMenuItem(id){
 const x=menu.find(v=>v.id===id);if(!x)return;
 if(!selectedTable()){msg("Choose a table before adding menu items.",true);return;}
 selectedMenuId=id;renderOptionChoices();
 const chosen=[...$("[data-option-select]").selectedOptions].map(o=>options.find(v=>v.id===o.value)).filter(Boolean),ids=chosen.map(o=>o.id).sort(),instructions=$("[data-item-instructions]").value.trim(),key=id+"|"+ids.join(",")+"|"+instructions,cart=currentCart();
 const existing=cart.find(v=>v.key===key);if(existing)existing.quantity++;else cart.push({...x,key,price_paise:x.price_paise+chosen.reduce((n,o)=>n+o.price_delta_paise,0),options:chosen,option_ids:ids,special_instructions:instructions,quantity:1});
 $("[data-option-select]").selectedIndex=-1;$("[data-item-instructions]").value="";persistCart(selectedTable());renderCart();msg(x.name+" added to "+tables.find(t=>t.id===selectedTable())?.name+".");
}
function renderCart(){
 const cart=currentCart(),table=tables.find(t=>t.id===selectedTable());
 $("[data-cart-table]").textContent=table?table.name:"No table selected";
 $("[data-cart]").innerHTML=cart.map((x,i)=>'<div class="waiter-order"><span><strong>'+esc(x.name)+'</strong><small>'+money(x.price_paise)+' each · '+esc(x.options.map(o=>o.name).join(", "))+(x.special_instructions?" · "+esc(x.special_instructions):"")+'</small></span><div class="qty"><button type="button" data-dec="'+i+'" aria-label="Decrease quantity">−</button><b>'+x.quantity+'</b><button type="button" data-inc="'+i+'" aria-label="Increase quantity">+</button><button type="button" data-remove="'+i+'">Remove</button></div></div>').join("")||'<p class="muted">Add items to start an order for this table.</p>';
 const total=cart.reduce((n,x)=>n+x.price_paise*x.quantity,0);$("[data-cart-total]").textContent=money(total);$("[data-cart-count]").textContent=cart.reduce((n,x)=>n+x.quantity,0)+" items";
 $("[data-submit-order]").disabled=!selectedTable()||!cart.length;
 $("[data-cart]").querySelectorAll("[data-inc]").forEach(b=>b.onclick=()=>{cart[Number(b.dataset.inc)].quantity++;persistCart(selectedTable());renderCart();});
 $("[data-cart]").querySelectorAll("[data-dec]").forEach(b=>b.onclick=()=>{const x=cart[Number(b.dataset.dec)];x.quantity--;if(x.quantity<=0)cart.splice(Number(b.dataset.dec),1);persistCart(selectedTable());renderCart();});
 $("[data-cart]").querySelectorAll("[data-remove]").forEach(b=>b.onclick=()=>{cart.splice(Number(b.dataset.remove),1);persistCart(selectedTable());renderCart();});
}
let chairSyncPromise=null;
async function ensureFloorPlanChairs(){
 if(!canManageTables()||!tables.length||chairSyncPromise)return chairSyncPromise;
 chairSyncPromise=(async()=>{
  const sections=[...new Set(tables.map(t=>t.section||"Main"))];
  for(const section of sections){
   const sectionTables=tables.filter(t=>(t.section||"Main")===section);
   const {data:existing,error}=await client.from("restaurant_floor_design_elements").select("id,style").eq("restaurant_id",rid).eq("section",section).eq("element_type","chair");
   if(error)throw error;
   const keys=new Set((existing||[]).map(x=>String(x.style?.table_id||"")+":"+String(x.style?.seat_index||"")));
   const rows=[];
   sectionTables.forEach((t,i)=>{
    const capacity=Math.max(1,Math.min(100,Number(t.capacity)||1));
    const shape={round:{w:104,h:104},square:{w:104,h:104},rectangle:{w:180,h:84}}[t.shape]||{w:150,h:76};
    const x=Number(t.position_x)>0?Number(t.position_x):24+(i%4)*174;
    const y=Number(t.position_y)>0?Number(t.position_y):24+Math.floor(i/4)*132;
    const cx=x+shape.w/2,cy=y+shape.h/2,rx=shape.w/2+25,ry=shape.h/2+25;
    for(let n=0;n<capacity;n++){
     if(keys.has(t.id+":"+n))continue;
     const angle=(-Math.PI/2)+(2*Math.PI*n/capacity),px=Math.max(0,Math.round(cx+Math.cos(angle)*rx-16)),py=Math.max(0,Math.round(cy+Math.sin(angle)*ry-16));
     rows.push({restaurant_id:rid,section,element_type:"chair",label:"Chair "+(n+1),position_x:px,position_y:py,width:32,height:32,rotation:Math.round(angle*180/Math.PI+90+360)%360,style:{table_id:t.id,table_name:t.name,seat_index:n,auto_generated:true}});
    }
   });
   for(let i=0;i<rows.length;i+=100){const {error:insertError}=await client.from("restaurant_floor_design_elements").insert(rows.slice(i,i+100));if(insertError)throw insertError;}
  }
 })().catch(error=>{console.warn("Automatic floor-plan chair creation failed:",error);msg("Tables are saved, but automatic chair creation failed: "+(error.message||"check floor-design permissions"),true);}).finally(()=>{chairSyncPromise=null;});
 return chairSyncPromise;
}
const refresh=window.serializePosRefresh?.(readWorkspace) || readWorkspace;
async function readWorkspace(){
 const [t,m,o,k,g]=await Promise.all([
 client.from("dining_tables").select("id,name,section,capacity,status,operational_status,shape,position_x,position_y,merge_group_id").eq("restaurant_id",rid).order("section").order("sort_order"),
 client.from("menu_items").select("id,name,price_paise,category_id,is_vegetarian").eq("restaurant_id",rid).eq("is_available",true).order("sort_order"),
 client.from("restaurant_orders").select("id,order_number,status,table_id,total_paise,created_at,dining_tables(name)").eq("restaurant_id",rid).in("status",["submitted","accepted","preparing","ready","served","completed","cancelled","voided"]).order("created_at",{ascending:false}).limit(60),
 client.from("menu_item_options").select("id,menu_item_id,option_group_id,option_type,name,price_delta_paise").eq("restaurant_id",rid).eq("is_active",true).order("sort_order"),
 client.from("menu_option_groups").select("id,menu_item_id,name,selection_mode,is_required,min_selections,max_selections").eq("restaurant_id",rid).eq("is_active",true).order("sort_order")
 ]);
 if(t.error||m.error||o.error||k.error||g.error)throw t.error||m.error||o.error||k.error||g.error;
 tables=t.data||[];menu=m.data||[];options=k.data||[];groups=g.data||[];
 await ensureFloorPlanChairs();
 const ts=$("[data-table-select]"),previous=ts.value;
 ts.innerHTML='<option value="">Choose available / occupied table</option>'+tables.slice().sort(naturalTableSort).filter(x=>(x.status==="available"||x.status==="occupied")&&(x.operational_status||"ready")==="ready"||x.id===previous).map(x=>'<option value="'+x.id+'">'+esc(x.name)+' · '+esc(x.section)+' · '+x.capacity+' seats'+(x.status==="available"?"":" · occupied")+'</option>').join("");const requestedTable=new URLSearchParams(window.location.search).get("table_id");if(requestedTable&&tables.some(x=>x.id===requestedTable))ts.value=requestedTable;
 if(tables.some(x=>x.id===previous))ts.value=previous;
 renderTablePicker();renderWaiterFloorPlan();renderMenu();renderOptionChoices();renderCart();
 const allOrders=o.data||[],terminal=new Set(["served","completed","cancelled","voided"]),activeOrders=allOrders.filter(x=>!terminal.has(String(x.status||"").toLowerCase())),completedOrders=allOrders.filter(x=>terminal.has(String(x.status||"").toLowerCase()));
 const orderRow=x=>'<div class="waiter-order"><span><strong>Order #'+esc(x.order_number)+'</strong><small>'+esc(x.dining_tables?.name||"Takeaway")+' · <span class="waiter-order-status '+esc(String(x.status||"").toLowerCase())+'">'+esc(String(x.status||"").replaceAll("_"," "))+'</span></small></span><b>'+money(x.total_paise)+'</b>'+(x.status==="ready"?'<button type="button" data-mark-served="'+x.id+'">Mark as Served</button>':"")+'</div>';
 $("[data-active-count]").textContent=activeOrders.length;$("[data-completed-count]").textContent=completedOrders.length;
 $("[data-active-orders]").innerHTML=activeOrders.map(orderRow).join("")||'<p class="muted">No active orders. New kitchen orders will appear here.</p>';
 $("[data-completed-orders]").innerHTML=completedOrders.map(orderRow).join("")||'<p class="muted">No completed orders yet. Orders move here after they are marked as Served.</p>';
 $("[data-order-tab='active']").classList.toggle("active",orderTab==="active");$("[data-order-tab='completed']").classList.toggle("active",orderTab==="completed");$("[data-order-tab='active']").setAttribute("aria-selected",String(orderTab==="active"));$("[data-order-tab='completed']").setAttribute("aria-selected",String(orderTab==="completed"));$("[data-active-orders]").hidden=orderTab!=="active";$("[data-completed-orders]").hidden=orderTab!=="completed";
 root.querySelectorAll("[data-mark-served]").forEach(b=>b.onclick=async()=>{b.disabled=true;msg("Marking order as served…");const {error}=await client.rpc("mark_waiter_order_served",{p_restaurant_id:rid,p_order_id:b.dataset.markServed});if(error){msg(error.message||"Could not mark order as served.",true);b.disabled=false;return;}orderTab="completed";msg("Order marked as served and moved to Completed Orders.");await refresh();});
}
function init(){
 if(!client){msg("Account service unavailable.",true);return;}
 rid=root.dataset.restaurantId||"";if(!rid){msg(root.dataset.membershipSelectionRequired==="true"?"Your account has multiple active restaurants. Select the restaurant context before using Waiter POS.":"No active restaurant is selected for this account. Ask the restaurant owner to activate your membership.",true);return;}
 window.addEventListener("funtastik:workspace-refresh",()=>refresh().catch(e=>msg(e.message||"Realtime refresh failed.",true)));
 const tableForm=$("[data-waiter-table-form]");
 if(tableForm)tableForm.addEventListener("submit",async event=>{
  event.preventDefault();if(!canManageTables()){msg("Only restaurant owners and managers can create tables.",true);return;}
  const fd=new FormData(tableForm),name=String(fd.get("name")||"").trim(),section=String(fd.get("section")||"Main").trim(),capacity=Number(fd.get("capacity")),count=Number(fd.get("count")||1),startValue=String(fd.get("start_number")||"").trim(),shape=normalizeTableShape(tableForm.elements.namedItem("shape")?.value||fd.get("shape")||"rectangle");
  if(!name||name.length>40||!section||!Number.isInteger(capacity)||capacity<1||capacity>100||!Number.isInteger(count)||count<1||count>100||!["round","square","rectangle"].includes(shape)){msg("Table name must be 1–40 characters. Also enter a floor, capacity (1–100), table count (1–100) and valid shape.",true);return;}
  const submit=tableForm.querySelector('button[type="submit"]');submit.disabled=true;msg("Preparing "+count+" table"+(count===1?"":"s")+"…");
  try{
   const existing=await client.from("dining_tables").select("name").eq("restaurant_id",rid);if(existing.error)throw existing.error;
   const used=new Set((existing.data||[]).map(x=>String(x.name||"").toLocaleLowerCase()));
   let first=Number(startValue);if(!startValue){const nums=(existing.data||[]).map(x=>{const m=String(x.name||"").match(/^Table\s+(\d+)$/i);return m?Number(m[1]):0;});first=Math.max(0,...nums)+1;}
   if(!Number.isInteger(first)||first<1){msg("Starting table number must be at least 1.",true);return;}
   const rows=Array.from({length:count},(_,i)=>({restaurant_id:rid,name:count===1?name:(/^Table\s+\d+$/i.test(name)?"Table "+(first+i):name+" "+(i+1)),section,capacity,shape}));
   const tooLong=rows.find(x=>x.name.length>40);if(tooLong)throw new Error('Generated table name "'+tooLong.name+'" exceeds the database limit of 40 characters. Use a shorter table prefix.');
   const duplicates=rows.filter(x=>used.has(x.name.toLocaleLowerCase()));if(duplicates.length){throw new Error("A table with the name "+duplicates[0].name+" already exists. Choose a different starting number or name.");}
   const {data:created,error}=await client.from("dining_tables").insert(rows).select("id,name,shape");if(error)throw error;
   if(!created||created.length!==rows.length)throw new Error("Supabase did not confirm creation of every requested table.");
   const wrongShape=created.filter(row=>normalizeTableShape(row.shape)!==shape);
   if(wrongShape.length){
    const ids=created.map(row=>row.id);
    const {data:corrected,error:shapeError}=await client.from("dining_tables").update({shape,updated_at:new Date().toISOString()}).eq("restaurant_id",rid).in("id",ids).select("id,shape");
    if(shapeError)throw new Error("Tables were created, but their requested "+shape+" shape could not be saved: "+shapeError.message);
    const stillWrong=(corrected||[]).filter(row=>normalizeTableShape(row.shape)!==shape);
    if(stillWrong.length)throw new Error("Tables were created, but the database is returning a different shape. Requested "+shape+"; saved value: "+String(stillWrong[0].shape||"empty")+".");
    created.forEach(row=>row.shape=shape);
   }
   await refresh();if(created.length===1){$("[data-table-select]").value=created[0].id;$("[data-table-select]").dispatchEvent(new Event("change",{bubbles:true}));renderTablePicker();}
   tableForm.reset();tableForm.elements.section.value=section;tableForm.elements.capacity.value="4";tableForm.elements.count.value="1";tableForm.elements.start_number.value="";tableForm.elements.shape.value="rectangle";
   msg(created.length+" table"+(created.length===1?"":"s")+" created on "+section+" with "+shape+" shape"+(created.length===1?".":"s. They are now available in Table Grid and Restaurant Floor Design."));
  }catch(error){msg(error.message||"Tables could not be created.",true);}
  finally{submit.disabled=false;}
 });
 root.querySelectorAll("[data-order-tab]").forEach(button=>button.onclick=()=>{orderTab=button.dataset.orderTab;const active=orderTab==="active";$("[data-active-orders]").hidden=!active;$("[data-completed-orders]").hidden=active;root.querySelectorAll("[data-order-tab]").forEach(tab=>{const selected=tab.dataset.orderTab===orderTab;tab.classList.toggle("active",selected);tab.setAttribute("aria-selected",String(selected));});});
 $("[data-menu-search]").oninput=renderMenu;
 $("[data-waiter-floor]").onchange=()=>{renderTablePicker();renderWaiterFloorPlan();};
 const shapeForm=$("[data-floor-shape-form]");
 const shapeSelect=$("[data-floor-shape]");
 let shapeSaveInProgress=false;
 const saveSelectedTableShape=async()=>{
  if(shapeSaveInProgress)return;
  if(!canManageTables()){msg("Only restaurant owners and managers can change table shapes.",true);return;}
  const id=canvasSelectedTableId(),shape=normalizeTableShape(shapeSelect.value);
  if(!id){msg("Select a table on the floor plan first. Click the table once; its name should appear in Selected table.",true);return;}
  const table=tables.find(t=>t.id===id);
  if(!table){msg("The selected table could not be found. Refresh the floor plan and select it again.",true);return;}
  if(normalizeTableShape(table.shape)===shape){renderWaiterFloorPlan();return;}
  const previous=table.shape;
  shapeSaveInProgress=true;
  shapeSelect.disabled=true;
  try{
   const {data:saved,error}=await client.from("dining_tables").update({shape,updated_at:new Date().toISOString()}).eq("restaurant_id",rid).eq("id",id).select("id,shape").maybeSingle();
   if(error)throw error;
   if(!saved)throw new Error("Supabase did not update this table. Check dining_tables UPDATE permissions and RLS policies.");
   table.shape=normalizeTableShape(saved.shape);
   shapeSelect.value=table.shape;
   renderWaiterFloorPlan();
   const selected=[...$("[data-waiter-floor-canvas]").querySelectorAll("[data-floor-table]")].find(el=>el.dataset.floorTable===id);
   if(selected)selected.classList.add("selected");
   msg(table.name+" changed to "+table.shape+".");
  }catch(error){
   table.shape=previous;
   shapeSelect.value=normalizeTableShape(previous);
   renderWaiterFloorPlan();
   msg("Table shape could not be changed: "+(error.message||error),true);
  }finally{
   shapeSaveInProgress=false;
   shapeSelect.disabled=false;
  }
 };
 if(shapeSelect)shapeSelect.onchange=()=>saveSelectedTableShape();
 if(shapeForm)shapeForm.onsubmit=async e=>{e.preventDefault();await saveSelectedTableShape();};
 root.querySelectorAll("[data-waiter-view]").forEach(button=>button.onclick=()=>{tableView=button.dataset.waiterView;root.querySelectorAll("[data-waiter-view]").forEach(x=>x.setAttribute("aria-pressed",String(x===button)));$("[data-waiter-table-grid]").hidden=tableView!=="grid";$("[data-waiter-floor-canvas]").hidden=tableView!=="floor";const shapeForm=$("[data-floor-shape-form]");if(shapeForm)shapeForm.hidden=tableView!=="floor"||!canManageTables();});
 $("[data-table-select]").onchange=()=>{renderCart();msg("Showing a separate cart for "+(tables.find(t=>t.id===selectedTable())?.name||"the selected table")+".");};
 $("[data-menu-select]").onchange=()=>{selectedMenuId=$("[data-menu-select]").value;renderOptionChoices();};
 $("[data-add-item]").onclick=()=>addMenuItem($("[data-menu-select]").value);
 $("[data-order-form]").onsubmit=async e=>{
  e.preventDefault();const tableId=selectedTable(),cart=currentCart();
  if(!tableId){msg("Choose a table before sending the order.",true);return;}
  if(!cart.length){msg("Add at least one item before sending the order.",true);return;}
  const fd=new FormData(e.currentTarget);msg("Sending "+cart.length+" line items for "+(tables.find(t=>t.id===tableId)?.name||"selected table")+" to kitchen…");
  const {data,error}=await client.rpc("place_waiter_order",{p_restaurant_id:rid,p_table_id:tableId,p_guest_count:Number(fd.get("guest_count")),p_customer_name:String(fd.get("customer_name")||""),p_notes:String(fd.get("notes")||""),p_items:cart.map(x=>({menu_item_id:x.id,quantity:x.quantity,option_ids:x.option_ids,special_instructions:x.special_instructions}))});
  if(error){msg(error.message||"Order could not be submitted.",true);return;}
  cartsByTable.delete(tableId);try{localStorage.removeItem(cartStorageKey(tableId));}catch(error){console.warn("Submitted waiter cart cleanup failed",error);}e.currentTarget.elements.customer_name.value="";e.currentTarget.elements.notes.value="";
  renderCart();msg("Order for "+(tables.find(t=>t.id===tableId)?.name||"selected table")+" submitted separately and sent to Kitchen POS. Order reference: "+data);
  await refresh();
 };
 $("[data-refresh]").onclick=()=>refresh().then(()=>msg("Tables and orders refreshed.")).catch(e=>msg(e.message,true));
 refresh().catch(e=>msg(e.message||"Could not load restaurant data.",true));
}
document.addEventListener("funtastik:workspace-ready",init);if(root.dataset.restaurantId)init();
})();