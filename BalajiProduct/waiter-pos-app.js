(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="waiter"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{},client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const $=s=>root.querySelector(s),money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format(n/100);
let rid="",tables=[],menu=[],options=[],groups=[],cart=[];
function msg(s,bad=false){const el=$("[data-waiter-message]");el.textContent=s;el.dataset.error=bad?"true":"false";el.hidden=!s;}
function esc(s){return String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));}
async function refresh(){
 const [t,m,o,k,g]=await Promise.all([
 client.from("dining_tables").select("id,name,section,capacity,status").eq("restaurant_id",rid).order("section").order("sort_order"),
 client.from("menu_items").select("id,name,price_paise,category_id").eq("restaurant_id",rid).eq("is_available",true).order("sort_order"),
 client.from("restaurant_orders").select("id,order_number,status,table_id,total_paise,created_at,dining_tables(name)").eq("restaurant_id",rid).in("status",["submitted","accepted","preparing","ready","served"]).order("created_at",{ascending:false}).limit(30),
 client.from("menu_item_options").select("id,menu_item_id,option_group_id,option_type,name,price_delta_paise").eq("restaurant_id",rid).eq("is_active",true).order("sort_order"),
 client.from("menu_option_groups").select("id,menu_item_id,name,selection_mode,is_required,min_selections,max_selections").eq("restaurant_id",rid).eq("is_active",true).order("sort_order")
 ]);
 if(t.error||m.error||o.error||k.error||g.error)throw t.error||m.error||o.error||k.error||g.error;
 tables=t.data||[];menu=m.data||[];options=k.data||[];groups=g.data||[];
 const ts=$("[data-table-select]");ts.innerHTML='<option value="">Choose available table</option>'+tables.filter(x=>x.status==="available").map(x=>'<option value="'+x.id+'">'+esc(x.name)+' · '+esc(x.section)+' · '+x.capacity+' seats</option>').join("");
 $("[data-menu-select]").innerHTML=menu.map(x=>'<option value="'+x.id+'">'+esc(x.name)+' — '+money(x.price_paise)+'</option>').join("");
 renderOptionChoices();
 $("[data-active-orders]").innerHTML=(o.data||[]).map(x=>'<div class="waiter-order"><strong>Order #'+x.order_number+'</strong><span>'+esc(x.dining_tables?.name||"Takeaway")+' · '+esc(x.status)+'</span><b>'+money(x.total_paise)+'</b></div>').join("")||'<p class="muted">No active orders.</p>';
 renderCart();
}
function renderOptionChoices(){const id=$("[data-menu-select]").value,list=options.filter(x=>x.menu_item_id===id);$("[data-option-select]").innerHTML=groups.filter(g=>g.menu_item_id===id).map(g=>{const children=list.filter(o=>o.option_group_id===g.id);return children.length?'<optgroup label="'+esc(g.name)+(g.is_required?' · required':'')+'">'+children.map(x=>'<option value="'+x.id+'">'+esc(x.name)+' ('+(x.price_delta_paise>=0?'+':'')+money(x.price_delta_paise)+')</option>').join("")+'</optgroup>':'';}).join("");}
function renderCart(){
 const el=$("[data-cart]");el.innerHTML=cart.map((x,i)=>'<div class="waiter-order"><span><strong>'+esc(x.name)+'</strong><small>'+money(x.price_paise)+' each · '+esc(x.options.map(o=>o.name).join(", "))+(x.special_instructions?" · "+esc(x.special_instructions):"")+'</small></span><div class="qty"><button type="button" data-dec="'+i+'" aria-label="Decrease quantity">−</button><b>'+x.quantity+'</b><button type="button" data-inc="'+i+'" aria-label="Increase quantity">+</button><button type="button" data-remove="'+i+'">Remove</button></div></div>').join("")||'<p class="muted">Add items to start an order.</p>';
 const total=cart.reduce((n,x)=>n+x.price_paise*x.quantity,0);$("[data-cart-total]").textContent=money(total);
 el.querySelectorAll("[data-inc]").forEach(b=>b.onclick=()=>{cart[Number(b.dataset.inc)].quantity++;renderCart();});
 el.querySelectorAll("[data-dec]").forEach(b=>b.onclick=()=>{const x=cart[Number(b.dataset.dec)];x.quantity--;if(x.quantity<=0)cart.splice(Number(b.dataset.dec),1);renderCart();});
 el.querySelectorAll("[data-remove]").forEach(b=>b.onclick=()=>{cart.splice(Number(b.dataset.remove),1);renderCart();});
}
function init(){
 if(!client){msg("Account service unavailable.",true);return;}
 rid=root.dataset.restaurantId||"";if(!rid)return;
 window.addEventListener("funtastik:workspace-refresh",()=>refresh().catch(e=>msg(e.message||"Realtime refresh failed.",true)));
 $("[data-menu-select]").onchange=renderOptionChoices;
 $("[data-add-item]").onclick=()=>{const id=$("[data-menu-select]").value,x=menu.find(v=>v.id===id);if(!x){msg("Choose an available menu item.",true);return;}const chosen=[...$("[data-option-select]").selectedOptions].map(o=>options.find(v=>v.id===o.value)).filter(Boolean),ids=chosen.map(o=>o.id).sort(),instructions=$("[data-item-instructions]").value.trim(),key=id+"|"+ids.join(",")+"|"+instructions;const existing=cart.find(v=>v.key===key);if(existing)existing.quantity++;else cart.push({...x,key,price_paise:x.price_paise+chosen.reduce((n,o)=>n+o.price_delta_paise,0),options:chosen,option_ids:ids,special_instructions:instructions,quantity:1});$("[data-option-select]").selectedIndex=-1;$("[data-item-instructions]").value="";renderCart();};
 $("[data-order-form]").onsubmit=async e=>{
  e.preventDefault();if(!cart.length){msg("Add at least one item before sending the order.",true);return;}
  const fd=new FormData(e.currentTarget);msg("Sending order to kitchen…");
  const {data,error}=await client.rpc("place_waiter_order",{p_restaurant_id:rid,p_table_id:fd.get("table_id"),p_guest_count:Number(fd.get("guest_count")),p_customer_name:String(fd.get("customer_name")||""),p_notes:String(fd.get("notes")||""),p_items:cart.map(x=>({menu_item_id:x.id,quantity:x.quantity,option_ids:x.option_ids,special_instructions:x.special_instructions}))});
  if(error){msg(error.message||"Order could not be submitted.",true);return;}
  cart=[];e.currentTarget.reset();renderCart();msg("Order submitted successfully and sent to Kitchen POS. Order reference: "+data);await refresh();
 };
 $("[data-refresh]").onclick=()=>refresh().then(()=>msg("Tables and orders refreshed.")).catch(e=>msg(e.message,true));
 refresh().catch(e=>msg(e.message||"Could not load restaurant data.",true));
}
document.addEventListener("funtastik:workspace-ready",init);if(root.dataset.restaurantId)init();
})();