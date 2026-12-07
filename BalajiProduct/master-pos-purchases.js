(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');if(!root)return;
const cfg=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=cfg.url&&cfg.anonKey&&window.supabase?.createClient?window.supabase.createClient(cfg.url,cfg.anonKey,{auth:{persistSession:true,autoRefreshToken:true}}):null;
const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format((Number(n)||0)/100);
function mount(){
 const restaurantId=root.dataset.restaurantId;if(!restaurantId)return;
 const grid=root.querySelector('[data-master-operations] .grid');
 if(!grid||grid.querySelector('[data-purchase-module]'))return;
 const card=document.createElement("article");card.className="card";card.dataset.purchaseModule="";
 card.innerHTML='<h2>Suppliers & purchase receiving</h2><p class="muted">Maintain supplier contacts and receive supplier invoices into tracked menu-item stock.</p><p data-purchase-message role="status" aria-live="polite"></p><form data-supplier-form><h3>Add supplier</h3><label>Supplier name <input name="name" maxlength="120" required></label><label>Phone <input name="phone" maxlength="40"></label><label>Email <input name="email" type="email" maxlength="254"></label><label>GSTIN <input name="gstin" maxlength="15"></label><label>Address <textarea name="address" maxlength="500"></textarea></label><button type="submit">Save supplier</button></form><form data-purchase-form><h3>Receive purchase invoice</h3><label>Supplier <select name="supplier" required data-supplier-select></select></label><label>Invoice number <input name="invoice" maxlength="80" required></label><label>Stock item <select name="item" required data-purchase-item></select></label><label>Quantity received <input name="quantity" type="number" min="0.001" step="0.001" required></label><label>Unit cost (₹) <input name="cost" type="number" min="0" step="0.01" required></label><button type="submit">Receive stock</button></form><h3>Recent purchases</h3><div data-purchase-list></div>';
 grid.append(card);
 const $=s=>card.querySelector(s),say=(s,bad=false)=>{const el=$("[data-purchase-message]");el.textContent=s;el.dataset.error=bad?"true":"false";};
 async function load(){
  const [sup,items,purchases]=await Promise.all([
   client.from("suppliers").select("id,name,is_active").eq("restaurant_id",restaurantId).order("name"),
   client.from("menu_items").select("id,name").eq("restaurant_id",restaurantId).eq("inventory_enabled",true).order("name"),
   client.from("purchases").select("id,invoice_number,total_cost_paise,received_at,suppliers(name),purchase_items(id)").eq("restaurant_id",restaurantId).order("received_at",{ascending:false}).limit(20)
  ]);
  for(const r of [sup,items,purchases])if(r.error)throw r.error;
  $("[data-supplier-select]").innerHTML=(sup.data||[]).filter(x=>x.is_active).map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
  $("[data-purchase-item]").innerHTML=(items.data||[]).map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
  $("[data-purchase-list]").innerHTML=(purchases.data||[]).map(x=>'<p><strong>'+esc(x.invoice_number)+'</strong> · '+esc(x.suppliers?.name||"Supplier")+' · '+money(x.total_cost_paise)+' · '+(x.purchase_items||[]).length+' line(s)</p>').join("")||'<p class="muted">No purchase invoices recorded.</p>';
 }
 card.querySelector("[data-supplier-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),gstin=String(fd.get("gstin")||"").trim().toUpperCase();
  if(gstin&&!/^[0-9A-Z]{15}$/.test(gstin)){say("GSTIN must contain 15 letters or digits.",true);return;}
  const {error}=await client.from("suppliers").insert({restaurant_id:restaurantId,name:String(fd.get("name")).trim(),phone:String(fd.get("phone")||"").trim()||null,email:String(fd.get("email")||"").trim()||null,gstin:gstin||null,address:String(fd.get("address")||"").trim()||null});
  if(error){say(error.message,true);return;}say("Supplier saved.");e.currentTarget.reset();await load();
 });
 card.querySelector("[data-purchase-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),quantity=Math.round(Number(fd.get("quantity"))*1000),cost=Math.round(Number(fd.get("cost"))*100);
  if(!Number.isSafeInteger(quantity)||quantity<=0||!Number.isSafeInteger(cost)||cost<0){say("Enter a valid quantity and unit cost.",true);return;}
  const {data,error}=await client.rpc("receive_stock_purchase",{p_restaurant_id:restaurantId,p_supplier_id:fd.get("supplier"),p_invoice_number:String(fd.get("invoice")).trim(),p_lines:[{menu_item_id:fd.get("item"),quantity_milli:quantity,unit_cost_paise:cost}],p_idempotency_key:crypto.randomUUID()});
  if(error){say(error.message,true);return;}say("Purchase received and stock updated atomically. Purchase reference: "+data);e.currentTarget.reset();await load();
 });
 load().catch(e=>say(e.message,true));
}
if(root.dataset.restaurantId)mount();
document.addEventListener("funtastik:workspace-ready",mount);
})();