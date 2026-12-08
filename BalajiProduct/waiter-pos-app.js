(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="waiter"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format(Number(n||0)/100);
let rid="",tables=[],menu=[],options=[],groups=[],orders=[],cartsByTable=new Map(),selectedMenuId="",activeView="grid";
function msg(s,bad=false){const el=$("[data-waiter-message]");el.textContent=s;el.dataset.error=bad?"true":"false";el.hidden=!s;}
function esc(s){return String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));}
function selectedTable(){return $("[data-table-select]").value||"";}
function currentCart(){const id=selectedTable();if(!id)return [];if(!cartsByTable.has(id))cartsByTable.set(id,[]);return cartsByTable.get(id);}
function statusLabel(status){return ({available:"Available",occupied:"Occupied",reserved:"Reserved",cleaning:"Cleaning",blocked:"Blocked"})[status]||String(status||"Available");}
function visibleTables(){const floor=$("[data-floor-filter]").value;return tables.filter(t=>!floor||String(t.section||"")===floor);}
function renderTableGrid(target="[data-table-grid]"){
 const host=$(target);if(!host)return;
 const activeByTable=new Map();for(const o of orders){if(o.table_id&&!activeByTable.has(o.table_id))activeByTable.set(o.table_id,o);}
 const list=visibleTables();
 host.innerHTML=list.map(t=>{const status=String(t.status||"available").toLowerCase(),order=activeByTable.get(t.id),canOpen=["available","occupied"].includes(status);return '<button type="button" class="table-tile '+esc(status)+'" data-table-open="'+esc(t.id)+'" '+(canOpen?"":"disabled")+'><span><span class="table-name">'+esc(t.name)+'</span><br><small>'+esc(t.section||"Main")+' · '+Number(t.capacity||0)+' seats</small></span><span><span class="table-status">'+esc(statusLabel(status))+'</span>'+(order?'<br><small>Order #'+esc(order.order_number)+' · '+esc(order.status)+'</small>':"")+'</span></button>';}).join("")||'<p class="muted">No tables found for this floor or section.</p>';
 host.querySelectorAll("[data-table-open]").forEach(b=>b.addEventListener("click",()=>openTable(b.dataset.tableOpen)));
}
function renderTableManagement(){
 const count=status=>tables.filter(t=>String(t.status||"available").toLowerCase()===status).length;
 $("[data-count-available]").textContent=count("available");$("[data-count-occupied]").textContent=count("occupied");$("[data-count-reserved]").textContent=count("reserved");$("[data-count-total]").textContent=tables.length;
 const filter=$("[data-floor-filter]"),previous=filter.value,sections=[...new Set(tables.map(t=>String(t.section||"Main")))].sort();
 filter.innerHTML='<option value="">All floors</option>'+sections.map(x=>'<option value="'+esc(x)+'">'+esc(x)+'</option>').join("");if(sections.includes(previous))filter.value=previous;
 renderTableGrid();renderTableGrid("[data-floor-grid]");
}
function openTable(id){
 const table=tables.find(t=>t.id===id);if(!table)return;
 if(!["available","occupied"].includes(String(table.status||"available").toLowerCase())){msg("This table is "+statusLabel(table.status).toLowerCase()+" and cannot accept a new order.",true);return;}
 const select=$("[data-table-select]");select.value=id;
 $("[data-order-workspace]").hidden=false;$("[data-order-workspace]").scrollIntoView({behavior:"smooth",block:"start"});
 renderCart();msg("Taking order for "+table.name+". This cart is kept separate from every other table.");
}
function renderMenu(){
 const q=$("[data-menu-search]").value.trim().toLocaleLowerCase();
 const filtered=menu.filter(x=>!q||String(x.name).toLocaleLowerCase().includes(q));
 const select=$("[data-menu-select]"),previous=select.value;
 select.innerHTML='<option value="">Choose menu item</option>'+filtered.map(x=>'<option value="'+esc(x.id)+'">'+esc(x.name)+' — '+money(x.price_paise)+'</option>').join("");
 if(filtered.some(x=>x.id===previous))select.value=previous;
 $("[data-menu-results]").innerHTML=filtered.map(x=>'<button type="button" class="menu-result" data-menu-pick="'+esc(x.id)+'"><span><strong>'+esc(x.name)+'</strong><small>'+money(x.price_paise)+'</small></span><b aria-hidden="true">＋</b></button>').join("")||'<p class="muted">No menu items match your search.</p>';
 $("[data-menu-results]").querySelectorAll("[data-menu-pick]").forEach(b=>b.onclick=()=>{select.value=b.dataset.menuPick;selectedMenuId=b.dataset.menuPick;renderOptionChoices();$("[data-add-item]").focus();});
}
function renderOptionChoices(){
 const id=selectedMenuId||$("[data-menu-select]").value,list=options.filter(x=>x.menu_item_id===id),host=$("[data-option-select]");
 host.replaceChildren();
 for(const group of groups.filter(g=>g.menu_item_id===id)){
  const children=list.filter(o=>o.option_group_id===group.id);if(!children.length)continue;
  const optgroup=document.createElement("optgroup");optgroup.label=group.name+(group.is_required?" · required":"");
  for(const option of children){const el=new Option(option.name+" ("+(option.price_delta_paise>=0?"+":"")+money(option.price_delta_paise)+")",option.id);optgroup.append(el);}
  host.append(optgroup);
 }
 host.multiple=groups.some(g=>g.menu_item_id===id&&g.selection_mode==="multiple");
 if(!host.multiple)host.size=1;
}
function addMenuItem(id){
 const item=menu.find(v=>v.id===id);if(!item)return;
 if(!selectedTable()){msg("Tap a table before adding menu items.",true);return;}
 selectedMenuId=id;renderOptionChoices();
 const selected=[...$("[data-option-select]").selectedOptions].map(o=>options.find(v=>v.id===o.value)).filter(Boolean),cart=currentCart();
 for(const group of groups.filter(g=>g.menu_item_id===id)){
  const n=selected.filter(o=>o.option_group_id===group.id).length,min=Number(group.min_selections??(group.is_required?1:0)),max=Number(group.max_selections??(group.selection_mode==="multiple"?99:1));
  if(n<min||n>max){msg("Choose "+(min===max?min:"between "+min+" and "+max)+" option(s) for "+group.name+".",true);return;}
 }
 const ids=selected.map(o=>o.id).sort(),instructions=$("[data-item-instructions]").value.trim(),key=id+"|"+ids.join(",")+"|"+instructions;
 const existing=cart.find(v=>v.key===key);
 if(existing)existing.quantity++;else cart.push({...item,key,price_paise:Number(item.price_paise)+selected.reduce((n,o)=>n+Number(o.price_delta_paise||0),0),options:selected,option_ids:ids,special_instructions:instructions,quantity:1});
 $("[data-option-select]").selectedIndex=-1;$("[data-item-instructions]").value="";renderCart();msg(item.name+" added to "+tables.find(t=>t.id===selectedTable())?.name+".");
}
function renderCart(){
 const cart=currentCart(),table=tables.find(t=>t.id===selectedTable());
 $("[data-cart-table]").textContent=table?table.name:"Choose a table";
 $("[data-cart]").innerHTML=cart.map((x,i)=>'<div class="waiter-order"><span><strong>'+esc(x.name)+'</strong><small>'+money(x.price_paise)+' each · '+esc(x.options.map(o=>o.name).join(", "))+(x.special_instructions?" · "+esc(x.special_instructions):"")+'</small></span><div class="qty"><button type="button" data-dec="'+i+'" aria-label="Decrease quantity">−</button><b>'+x.quantity+'</b><button type="button" data-inc="'+i+'" aria-label="Increase quantity">+</button><button type="button" data-remove="'+i+'">Remove</button></div></div>').join("")||'<p class="muted">Add items to start an order for this table.</p>';
 $("[data-cart-total]").textContent=money(cart.reduce((n,x)=>n+x.price_paise*x.quantity,0));$("[data-cart-count]").textContent=cart.reduce((n,x)=>n+x.quantity,0)+" items";$("[data-submit-order]").disabled=!selectedTable()||!cart.length;
 $("[data-cart]").querySelectorAll("[data-inc]").forEach(b=>b.onclick=()=>{cart[Number(b.dataset.inc)].quantity++;renderCart();});
 $("[data-cart]").querySelectorAll("[data-dec]").forEach(b=>b.onclick=()=>{const i=Number(b.dataset.dec),x=cart[i];x.quantity--;if(x.quantity<=0)cart.splice(i,1);renderCart();});
 $("[data-cart]").querySelectorAll("[data-remove]").forEach(b=>b.onclick=()=>{cart.splice(Number(b.dataset.remove),1);renderCart();});
}
function renderOrders(){
 $("[data-active-orders]").innerHTML=orders.map(x=>'<div class="waiter-order"><span><strong>Order #'+esc(x.order_number)+'</strong><small>'+esc(x.dining_tables?.name||"Takeaway")+' · '+esc(x.status)+'</small></span><b>'+money(x.total_paise)+'</b>'+(x.status==="ready"?'<button type="button" data-mark-served="'+esc(x.id)+'">Mark as Served</button>':"")+'</div>').join("")||'<p class="muted">No active orders.</p>';
 $("[data-active-orders]").querySelectorAll("[data-mark-served]").forEach(b=>b.onclick=async()=>{b.disabled=true;msg("Marking order as served…");const {error}=await client.rpc("mark_waiter_order_served",{p_restaurant_id:rid,p_order_id:b.dataset.markServed});if(error){msg(error.message||"Could not mark order as served.",true);b.disabled=false;return;}msg("Order marked as served and table released.");await refresh();});
}
async function refresh(){
 const [t,m,o,k,g]=await Promise.all([
 client.from("dining_tables").select("id,name,section,capacity,status").eq("restaurant_id",rid).order("section").order("sort_order"),
 client.from("menu_items").select("id,name,price_paise,category_id").eq("restaurant_id",rid).eq("is_available",true).order("sort_order"),
 client.from("restaurant_orders").select("id,order_number,status,table_id,total_paise,created_at,dining_tables(name)").eq("restaurant_id",rid).in("status",["submitted","accepted","preparing","ready","served"]).order("created_at",{ascending:false}).limit(50),
 client.from("menu_item_options").select("id,menu_item_id,option_group_id,option_type,name,price_delta_paise").eq("restaurant_id",rid).eq("is_active",true).order("sort_order"),
 client.from("menu_option_groups").select("id,menu_item_id,name,selection_mode,is_required,min_selections,max_selections").eq("restaurant_id",rid).eq("is_active",true).order("sort_order")
 ]);
 if(t.error||m.error||o.error||k.error||g.error)throw t.error||m.error||o.error||k.error||g.error;
 tables=t.data||[];menu=m.data||[];orders=o.data||[];options=k.data||[];groups=g.data||[];
 const ts=$("[data-table-select]"),previous=ts.value,requested=new URLSearchParams(window.location.search).get("table_id");
 ts.innerHTML='<option value="">Choose table</option>'+tables.filter(x=>["available","occupied"].includes(String(x.status||"available").toLowerCase())).map(x=>'<option value="'+esc(x.id)+'">'+esc(x.name)+' · '+esc(x.section||"Main")+' · '+Number(x.capacity||0)+' seats'+(x.status==="occupied"?" · occupied":"")+'</option>').join("");
 if(requested&&tables.some(x=>x.id===requested))ts.value=requested;else if(tables.some(x=>x.id===previous))ts.value=previous;
 renderTableManagement();renderMenu();renderOptionChoices();renderCart();renderOrders();
}
function init(){
 if(!client){msg("Account service unavailable.",true);return;}
 rid=root.dataset.restaurantId||"";if(!rid){msg("No restaurant is connected to this account yet. Connect an existing restaurant to load its tables and menu.",true);return;}
 window.addEventListener("funtastik:workspace-refresh",()=>refresh().catch(e=>msg(e.message||"Realtime refresh failed.",true)));
 $("[data-menu-search]").oninput=renderMenu;
 $("[data-menu-select]").onchange=()=>{selectedMenuId=$("[data-menu-select]").value;renderOptionChoices();};
 $("[data-add-item]").onclick=()=>addMenuItem($("[data-menu-select]").value);
 $("[data-table-select]").onchange=()=>renderCart();
 $("[data-floor-filter]").onchange=()=>{renderTableGrid();renderTableGrid("[data-floor-grid]");};
 root.querySelectorAll("[data-table-view]").forEach(b=>b.onclick=()=>{activeView=b.dataset.tableView;root.querySelectorAll("[data-table-view]").forEach(x=>{x.classList.toggle("active",x===b);x.setAttribute("aria-selected",String(x===b));});$("[data-table-grid]").hidden=activeView!=="grid";$("[data-floor-plan]").hidden=activeView!=="floor";$("[data-reservations]").hidden=activeView!=="reservations";});
 $("[data-back-tables]").onclick=()=>{$("[data-order-workspace]").hidden=true;$("[data-table-management-title]").scrollIntoView?.({behavior:"smooth",block:"start"});};
 root.querySelectorAll("[data-refresh]").forEach(b=>b.onclick=()=>refresh().then(()=>msg("Tables, menu and orders refreshed.")).catch(e=>msg(e.message,true)));
 $("[data-order-form]").onsubmit=async e=>{
  e.preventDefault();const tableId=selectedTable(),cart=currentCart();
  if(!tableId){msg("Choose a table before sending the order.",true);return;}if(!cart.length){msg("Add at least one item before sending the order.",true);return;}
  const button=$("[data-submit-order]");button.disabled=true;const fd=new FormData(e.currentTarget);
  msg("Sending this table's order to the kitchen…");
  try{
   const {data,error}=await client.rpc("place_waiter_order",{p_restaurant_id:rid,p_table_id:tableId,p_guest_count:Number(fd.get("guest_count")),p_customer_name:String(fd.get("customer_name")||""),p_notes:String(fd.get("notes")||""),p_items:cart.map(x=>({menu_item_id:x.id,quantity:x.quantity,option_ids:x.option_ids,special_instructions:x.special_instructions}))});
   if(error)throw error;
   const tableName=tables.find(t=>t.id===tableId)?.name||"selected table";cartsByTable.delete(tableId);e.currentTarget.elements.customer_name.value="";e.currentTarget.elements.notes.value="";
   msg("Order for "+tableName+" submitted separately to Kitchen POS. Order reference: "+data);$("[data-order-workspace]").hidden=true;await refresh();
  }catch(error){msg(error.message||"Order could not be submitted.",true);}
  finally{button.disabled=false;renderCart();}
 };
 refresh().catch(e=>msg(e.message||"Could not load restaurant data.",true));
}
document.addEventListener("funtastik:workspace-ready",init);if(root.dataset.restaurantId)init();
})();