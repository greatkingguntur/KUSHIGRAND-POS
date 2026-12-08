(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="waiter"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format(n/100);
let rid="",tables=[],menu=[],options=[],groups=[],categories=[],cartsByTable=new Map(),selectedMenuId="";
function msg(s,bad=false){const el=$("[data-waiter-message]");el.textContent=s;el.dataset.error=bad?"true":"false";el.hidden=!s;}
function esc(s){return String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));}
function selectedTable(){return $("[data-table-select]").value||"";}
function currentCart(){const id=selectedTable();if(!id)return [];if(!cartsByTable.has(id))cartsByTable.set(id,[]);return cartsByTable.get(id);}
function normalizeSearch(value){return String(value??"").normalize("NFKD").replace(/[\\u0300-\\u036f]/g,"").toLocaleLowerCase().trim().replace(/\\s+/g," ");}
function renderMenu(){
 const q=normalizeSearch($("[data-menu-search]").value);
 const filtered=menu.filter(x=>{const category=categories.find(c=>c.id===x.category_id)?.name||"";return !q||normalizeSearch([x.name,x.sku,x.description,category].join(" ")).includes(q);});
 $("[data-menu-results]").innerHTML=filtered.map(x=>'<button type="button" role="option" aria-selected="'+(selectedMenuId===x.id?"true":"false")+'" class="menu-result'+(selectedMenuId===x.id?" is-selected":"")+'" data-menu-select-item="'+x.id+'"><span><strong>'+esc(x.name)+'</strong><small>'+esc(categories.find(c=>c.id===x.category_id)?.name||"Menu item")+' · '+money(x.price_paise)+'</small></span><b aria-hidden="true">'+(selectedMenuId===x.id?"✓":"＋")+'</b></button>').join("")||'<p class="muted">No matching menu items. Try a shorter dish name.</p>';
 $("[data-menu-results]").querySelectorAll("[data-menu-select-item]").forEach(b=>b.onclick=()=>{selectedMenuId=b.dataset.menuSelectItem;renderMenu();renderOptionChoices();msg((menu.find(x=>x.id===selectedMenuId)?.name||"Item")+" selected. Choose options if needed, then tap Add selected item.");});
}
function renderOptionChoices(){const id=selectedMenuId,list=options.filter(x=>x.menu_item_id===id);$("[data-option-select]").innerHTML=groups.filter(g=>g.menu_item_id===id).map(g=>{const children=list.filter(o=>o.option_group_id===g.id);return children.length?'<optgroup label="'+esc(g.name)+(g.is_required?' · required':'')+'">'+children.map(x=>'<option value="'+x.id+'">'+esc(x.name)+' ('+(x.price_delta_paise>=0?'+':'')+money(x.price_delta_paise)+')</option>').join("")+'</optgroup>':'';}).join("");}
function addMenuItem(id){
 const x=menu.find(v=>v.id===id);if(!x)return;
 if(!selectedTable()){msg("Choose a table before adding menu items.",true);return;}
 selectedMenuId=id;renderOptionChoices();
 const chosen=[...$("[data-option-select]").selectedOptions].map(o=>options.find(v=>v.id===o.value)).filter(Boolean),ids=chosen.map(o=>o.id).sort(),instructions=$("[data-item-instructions]").value.trim(),key=id+"|"+ids.join(",")+"|"+instructions,cart=currentCart();
 const existing=cart.find(v=>v.key===key);if(existing)existing.quantity++;else cart.push({...x,key,price_paise:x.price_paise+chosen.reduce((n,o)=>n+o.price_delta_paise,0),options:chosen,option_ids:ids,special_instructions:instructions,quantity:1});
 $("[data-option-select]").selectedIndex=-1;$("[data-item-instructions]").value="";renderCart();msg(x.name+" added to "+tables.find(t=>t.id===selectedTable())?.name+".");
}
function renderCart(){
 const cart=currentCart(),table=tables.find(t=>t.id===selectedTable());
 $("[data-cart-table]").textContent=table?table.name:"No table selected";
 $("[data-cart]").innerHTML=cart.map((x,i)=>'<div class="waiter-order"><span><strong>'+esc(x.name)+'</strong><small>'+money(x.price_paise)+' each · '+esc(x.options.map(o=>o.name).join(", "))+(x.special_instructions?" · "+esc(x.special_instructions):"")+'</small></span><div class="qty"><button type="button" data-dec="'+i+'" aria-label="Decrease quantity">−</button><b>'+x.quantity+'</b><button type="button" data-inc="'+i+'" aria-label="Increase quantity">+</button><button type="button" data-remove="'+i+'">Remove</button></div></div>').join("")||'<p class="muted">Add items to start an order for this table.</p>';
 const total=cart.reduce((n,x)=>n+x.price_paise*x.quantity,0);$("[data-cart-total]").textContent=money(total);$("[data-cart-count]").textContent=cart.reduce((n,x)=>n+x.quantity,0)+" items";
 $("[data-submit-order]").disabled=!selectedTable()||!cart.length;
 $("[data-cart]").querySelectorAll("[data-inc]").forEach(b=>b.onclick=()=>{cart[Number(b.dataset.inc)].quantity++;renderCart();});
 $("[data-cart]").querySelectorAll("[data-dec]").forEach(b=>b.onclick=()=>{const x=cart[Number(b.dataset.dec)];x.quantity--;if(x.quantity<=0)cart.splice(Number(b.dataset.dec),1);renderCart();});
 $("[data-cart]").querySelectorAll("[data-remove]").forEach(b=>b.onclick=()=>{cart.splice(Number(b.dataset.remove),1);renderCart();});
}
async function refresh(){
 const [t,m,o,k,g,c]=await Promise.all([
 client.from("dining_tables").select("id,name,section,capacity,status").eq("restaurant_id",rid).order("section").order("sort_order"),
 client.from("menu_items").select("id,name,price_paise,category_id").eq("restaurant_id",rid).eq("is_available",true).order("sort_order"),
 client.from("restaurant_orders").select("id,order_number,status,table_id,total_paise,created_at,dining_tables(name)").eq("restaurant_id",rid).in("status",["submitted","accepted","preparing","ready","served"]).order("created_at",{ascending:false}).limit(30),
 client.from("menu_item_options").select("id,menu_item_id,option_group_id,option_type,name,price_delta_paise").eq("restaurant_id",rid).eq("is_active",true).order("sort_order"),
 client.from("menu_option_groups").select("id,menu_item_id,name,selection_mode,is_required,min_selections,max_selections").eq("restaurant_id",rid).eq("is_active",true).order("sort_order"),
 client.from("menu_categories").select("id,name").eq("restaurant_id",rid).order("sort_order")
 ]);
 if(t.error||m.error||o.error||k.error||g.error||c.error)throw t.error||m.error||o.error||k.error||g.error||c.error;
 tables=t.data||[];menu=m.data||[];options=k.data||[];groups=g.data||[];categories=c.data||[];
 const ts=$("[data-table-select]"),previous=ts.value;
 ts.innerHTML='<option value="">Choose available table</option>'+tables.filter(x=>x.status==="available"||x.id===previous).map(x=>'<option value="'+x.id+'">'+esc(x.name)+' · '+esc(x.section)+' · '+x.capacity+' seats'+(x.status==="available"?"":" · occupied")+'</option>').join("");
 if(tables.some(x=>x.id===previous))ts.value=previous;
 renderMenu();renderOptionChoices();renderCart();
 $("[data-active-orders]").innerHTML=(o.data||[]).map(x=>'<div class="waiter-order"><strong>Order #'+x.order_number+'</strong><span>'+esc(x.dining_tables?.name||"Takeaway")+' · '+esc(x.status)+'</span><b>'+money(x.total_paise)+'</b></div>').join("")||'<p class="muted">No active orders.</p>';
}
function init(){
 if(!client){msg("Account service unavailable.",true);return;}
 rid=root.dataset.restaurantId||"";if(!rid)return;
 window.addEventListener("funtastik:workspace-refresh",()=>refresh().catch(e=>msg(e.message||"Realtime refresh failed.",true)));
 $("[data-menu-search]").oninput=renderMenu;
 $("[data-table-select]").onchange=()=>{renderCart();msg("Showing a separate cart for "+(tables.find(t=>t.id===selectedTable())?.name||"the selected table")+".");};
 $("[data-add-item]").onclick=()=>{if(!selectedMenuId){msg("Search and select a menu item first.",true);return;}addMenuItem(selectedMenuId);};
 $("[data-order-form]").onsubmit=async e=>{
  e.preventDefault();const tableId=selectedTable(),cart=currentCart();
  if(!tableId){msg("Choose a table before sending the order.",true);return;}
  if(!cart.length){msg("Add at least one item before sending the order.",true);return;}
  const fd=new FormData(e.currentTarget);msg("Sending "+cart.length+" line items for "+(tables.find(t=>t.id===tableId)?.name||"selected table")+" to kitchen…");
  const {data,error}=await client.rpc("place_waiter_order",{p_restaurant_id:rid,p_table_id:tableId,p_guest_count:Number(fd.get("guest_count")),p_customer_name:String(fd.get("customer_name")||""),p_notes:String(fd.get("notes")||""),p_items:cart.map(x=>({menu_item_id:x.id,quantity:x.quantity,option_ids:x.option_ids,special_instructions:x.special_instructions}))});
  if(error){msg(error.message||"Order could not be submitted.",true);return;}
  cartsByTable.delete(tableId);e.currentTarget.elements.customer_name.value="";e.currentTarget.elements.notes.value="";
  renderCart();msg("Order for "+(tables.find(t=>t.id===tableId)?.name||"selected table")+" submitted separately and sent to Kitchen POS. Order reference: "+data);
  await refresh();
 };
 $("[data-refresh]").onclick=()=>refresh().then(()=>msg("Tables and orders refreshed.")).catch(e=>msg(e.message,true));
 refresh().catch(e=>msg(e.message||"Could not load restaurant data.",true));
}
document.addEventListener("funtastik:workspace-ready",init);if(root.dataset.restaurantId)init();
})();