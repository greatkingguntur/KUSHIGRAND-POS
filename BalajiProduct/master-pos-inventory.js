(function(){
"use strict";
const root=document.querySelector('[data-pos-workspace="master"]');
if(!root)return;
const config=window.FUNTASTIK_SUPABASE_CONFIG||{};
const client=config.url&&config.anonKey&&window.supabase?.createClient
 ?window.supabase.createClient(config.url,config.anonKey,{auth:{persistSession:true,autoRefreshToken:true}})
 :null;
const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const money=n=>new Intl.NumberFormat("en-IN",{style:"currency",currency:"INR"}).format((Number(n)||0)/100);
const milli=n=>Number(n||0)/1000;
function mount(){
 const restaurantId=root.dataset.restaurantId;if(!restaurantId)return;
 const grid=root.querySelector('[data-master-operations] .grid');
 if(!grid||grid.querySelector('[data-inventory-module]'))return;
 const card=document.createElement("article");
 card.className="card";card.dataset.inventoryModule="";
 card.innerHTML=`
 <h2>Inventory & ingredients</h2>
 <p class="muted">Track menu-item stock, ingredient quantities, low-stock thresholds and recipe consumption quantities.</p>
 <div data-inventory-message role="status" aria-live="polite"></div>
 <h3>Menu item stock</h3><form data-stock-enable>
  <label>Menu item <select name="item" required data-stock-item></select></label>
  <label>Opening stock <input name="opening" type="number" min="0" step="0.001" value="0" required></label>
  <label>Low-stock threshold <input name="threshold" type="number" min="0" step="0.001" value="0" required></label>
  <button type="submit">Enable / update tracking</button>
 </form><div data-stock-list></div>
 <h3>Ingredients</h3><form data-ingredient-form>
  <label>Name <input name="name" maxlength="120" required></label>
  <label>Unit <select name="unit"><option value="g">Grams (g)</option><option value="ml">Millilitres (ml)</option><option value="each">Each</option></select></label>
  <label>Opening quantity <input name="opening" type="number" min="0" step="0.001" value="0" required></label>
  <label>Low-stock threshold <input name="threshold" type="number" min="0" step="0.001" value="0" required></label>
  <button type="submit">Add ingredient</button>
 </form><div data-ingredient-list></div>
 <h3>Stock adjustment</h3><form data-ingredient-adjust>
  <label>Ingredient <select name="ingredient" required data-ingredient-select></select></label>
  <label>Quantity change (+ restock / − adjustment) <input name="delta" type="number" step="0.001" required></label>
  <label>Reason <input name="reason" maxlength="500" required></label>
  <button type="submit">Save stock movement</button>
 </form>
 <h3>Recipe components</h3><form data-recipe-form>
  <label>Menu item <select name="item" required data-recipe-item></select></label>
  <label>Ingredient <select name="ingredient" required data-recipe-ingredient></select></label>
  <label>Quantity per menu item <input name="quantity" type="number" min="0.001" step="0.001" required></label>
  <button type="submit">Save recipe component</button>
 </form><div data-recipe-list></div>`;
 grid.append(card);
 const $=s=>card.querySelector(s),say=(s,bad=false)=>{const el=$("[data-inventory-message]");el.textContent=s;el.dataset.error=bad?"true":"false";};
 const paise=v=>{const n=Math.round(Number(v)*100);if(!Number.isSafeInteger(n)||n<0)throw Error("Enter a valid non-negative price/quantity.");return n;};
 const toMilli=v=>{const n=Math.round(Number(v)*1000);if(!Number.isSafeInteger(n)||n<0)throw Error("Enter a valid non-negative quantity.");return n;};
 async function load(){
  const [items,ingredients]=await Promise.all([
   client.from("menu_items").select("id,name,inventory_enabled,stock_quantity_milli,low_stock_threshold_milli").eq("restaurant_id",restaurantId).order("name"),
   client.from("ingredients").select("id,name,unit_code,stock_quantity_milli,low_stock_threshold_milli,is_active").eq("restaurant_id",restaurantId).order("name")
  ]);
  if(items.error)throw items.error;if(ingredients.error)throw ingredients.error;
  const menu=items.data||[],ings=ingredients.data||[];
  const opts=rows=>rows.map(x=>'<option value="'+x.id+'">'+esc(x.name)+'</option>').join("");
  $("[data-stock-item]").innerHTML=opts(menu);$("[data-recipe-item]").innerHTML=opts(menu);
  $("[data-ingredient-select]").innerHTML=opts(ings.filter(x=>x.is_active));
  $("[data-recipe-ingredient]").innerHTML=opts(ings.filter(x=>x.is_active));
  $("[data-stock-list]").innerHTML=menu.filter(x=>x.inventory_enabled).map(x=>'<p>'+esc(x.name)+' — '+milli(x.stock_quantity_milli)+' available; low at '+milli(x.low_stock_threshold_milli)+'</p>').join("")||'<p class="muted">No menu-item stock tracking enabled.</p>';
  $("[data-ingredient-list]").innerHTML=ings.map(x=>'<p><strong>'+esc(x.name)+'</strong> — '+milli(x.stock_quantity_milli)+' '+esc(x.unit_code)+(x.stock_quantity_milli<=x.low_stock_threshold_milli?' · LOW STOCK':'')+(x.is_active?'':' · Inactive')+'</p>').join("")||'<p class="muted">No ingredients added.</p>';
  const recipes=await client.from("recipe_components").select("id,menu_item_id,ingredient_id,quantity_per_menu_unit_milli,menu_items(name),ingredients(name,unit_code)").eq("restaurant_id",restaurantId);
  if(recipes.error)throw recipes.error;
  $("[data-recipe-list]").innerHTML=(recipes.data||[]).map(x=>'<p>'+esc(x.menu_items?.name||"Menu item")+' → '+esc(x.ingredients?.name||"Ingredient")+' · '+milli(x.quantity_per_menu_unit_milli)+' '+esc(x.ingredients?.unit_code||"")+'</p>').join("")||'<p class="muted">No recipe components configured.</p>';
 }
 card.querySelector("[data-stock-enable]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget),id=fd.get("item");
  try{
   const opening=toMilli(fd.get("opening")),threshold=toMilli(fd.get("threshold"));
   const current=await client.from("menu_items").select("inventory_enabled").eq("restaurant_id",restaurantId).eq("id",id).single();
   if(current.error)throw current.error;
   if(current.data.inventory_enabled){const r=await client.from("menu_items").update({low_stock_threshold_milli:threshold}).eq("restaurant_id",restaurantId).eq("id",id);if(r.error)throw r.error;say("Low-stock threshold updated. Existing stock was preserved.");}
   else{const r=await client.from("menu_items").update({inventory_enabled:true,stock_quantity_milli:opening,low_stock_threshold_milli:threshold}).eq("restaurant_id",restaurantId).eq("id",id);if(r.error)throw r.error;say("Inventory tracking enabled.");}
   await load();
  }catch(err){say(err.message,true);}
 });
 card.querySelector("[data-ingredient-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget);
  try{
   const opening=toMilli(fd.get("opening")),threshold=toMilli(fd.get("threshold"));
   const r=await client.from("ingredients").insert({restaurant_id:restaurantId,name:String(fd.get("name")).trim(),unit_code:fd.get("unit"),stock_quantity_milli:opening,low_stock_threshold_milli:threshold}).select("id").single();
   if(r.error)throw r.error;
   if(opening>0){const movement=await client.from("ingredient_movements").insert({restaurant_id:restaurantId,ingredient_id:r.data.id,movement_type:"opening",quantity_delta_milli:opening,stock_after_milli:opening,idempotency_key:"opening-"+r.data.id,reason:"Opening balance"});if(movement.error)throw movement.error;}
   say("Ingredient created.");e.currentTarget.reset();await load();
  }catch(err){say(err.message,true);}
 });
 card.querySelector("[data-ingredient-adjust]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget);
  try{
   const delta=Math.round(Number(fd.get("delta"))*1000);
   if(!Number.isSafeInteger(delta)||delta===0)throw Error("Quantity change must be non-zero.");
   const {data,error}=await client.rpc("adjust_ingredient_stock",{p_restaurant_id:restaurantId,p_ingredient_id:fd.get("ingredient"),p_delta_milli:delta,p_reason:String(fd.get("reason")).trim(),p_idempotency_key:crypto.randomUUID()});
   if(error)throw error;say("Stock movement saved. New stock: "+milli(data));e.currentTarget.reset();await load();
  }catch(err){say(err.message,true);}
 });
 card.querySelector("[data-recipe-form]").addEventListener("submit",async e=>{
  e.preventDefault();const fd=new FormData(e.currentTarget);
  try{
   const quantity=toMilli(fd.get("quantity"));if(quantity===0)throw Error("Recipe quantity must be greater than zero.");
   const r=await client.from("recipe_components").upsert({restaurant_id:restaurantId,menu_item_id:fd.get("item"),ingredient_id:fd.get("ingredient"),quantity_per_menu_unit_milli:quantity},{onConflict:"restaurant_id,menu_item_id,ingredient_id"});
   if(r.error)throw r.error;say("Recipe component saved.");await load();
  }catch(err){say(err.message,true);}
 });
 await load();
 }
 async function ready(){if(!client||!restaurantId)return;try{await load();}catch(e){say(e.message,true);}}
 if(restaurantId)ready();
 else root.addEventListener("funtastik:workspace-ready",ready,{once:true});
}
document.addEventListener("funtastik:workspace-ready",mount);
if(root.dataset.restaurantId)mount();
})();